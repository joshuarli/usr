##! The subagent-bridge MCP server, its owner endpoints and the owner client, run through the launcher from copied checkouts.
##!
##! Most cases replace the programs that the server runs for calls and owner commands with ones whose effect and timing the case controls.

use bridge_checkout
use xsh_test

type FullPipe = {location: Path, reader: Int}
type Server = {child: ProcessHandle, input: Int, home: Path}
type Repository = {root: Path, lane: Path, directory: Path, base: Str}
type Inert = {enabled: Bool, extra: Map[Str], text: Str}
type Owned = {server: Server, repository: Repository, id: Str, target: Map[Any]}

const CASES = [
  "the-server-answers-the-mcp-handshake", "bad-lines-do-not-stop-the-server",
  "complaints-that-nobody-reads-do-not-stop-the-server", "a-client-that-stops-reading-holds-up-nobody", "a-bridge-that-is-off-is-inert", "native-parents-are-refused",
  "the-switch-is-read-at-every-call", "each-call-runs-the-current-source", "failures-carry-the-reported-message", "a-slow-call-blocks-nothing",
  "a-stopped-server-finishes-its-calls", "a-call-gets-its-owner", "an-owner-serves-only-its-jobs", "bad-owner-requests-are-refused",
  "a-command-runs-once", "a-crash-is-uncertain-only-after-admission", "a-new-server-never-replays", "owners-of-one-repository-count-up",
  "the-owner-client-checks-its-flags", "native-sessions-only-observe-and-interrupt", "a-broken-journal-fails-only-its-command",
  "a-held-generation-blocks-only-its-call", "a-lost-scratch-directory-is-not-missed", "every-request-gets-an-answer", "waiting-calls-delay-nothing-else",
  "a-lost-client-loses-no-receipt", "a-burst-for-one-repository-waits-for-places", "queued-calls-are-dropped", "held-calls-are-dropped",
  "a-killed-server-s-scratch-directories-are-removed", "a-full-server-fits-into-256-descriptors",
  "calls-still-being-read-are-dropped", "commands-that-create-the-journal-together-are-all-kept",
]
const TOOLS = ["worker_model_check", "worker_start", "worker_status", "worker_resume", "worker_rollback", "worker_steer", "worker_reply", "worker_handoff", "worker_cancel"]
const FAKE = r"""use json_record as records

let control = fp"{env.get("BRIDGE_TEST_CONTROL")?}"

proc note(name: Str, line: Str) -> Result[Unit, Error] {
  let _ = (control / name).write_new("")
  let descriptor = unix.open_fd(control / name, write: true, flags: ["append"])?
  defer { let _ = unix.close_fd(descriptor) }
  unix.write_all_fd(descriptor, bytes.from_text(line + "\n"))
}

proc release(name: Str) -> Result[Unit, Error] {
  while !(control / name).exists()? { time.sleep(10ms)? }
  Ok()
}

proc fail(text: Str) -> Result[Unit, Error] {
  io.write_stderr(text)?
  exit 1
}
"""
const CALLS = FAKE + r"""
note("calls", args[0])?
if args[0] == "--bridge-schemas" {
  print (json.encode([{name: "fake", description: "A fake", inputSchema: {type: "object"}}])?)
  exit 0
}
let params = json.decode(io.stdin_bytes()?.decode_lossy())?.require(Map[Any])?["params"].require(Map[Any])?
match records.text(params, "name") ?? "" {
  "slow" => release("slow")?
  "worker_cancel" => { if records.field(params, "arguments") == {hold: true} { release("cancel")? } }
  "fail" => fail("a warning\nsubagent-bridge: Error: first line\nsecond line\n")?
  "silent" => fail("")?
  "absent" => fail("subagent-bridge: Error: Unknown tool\n")?
  else => ()
}
# On macOS, stat of /dev/fd/N fails with EBADF while another process does the same.
let exposed = [fd for fd in [1, 2] if unix.fd_stat(fd)?.mode.bit_and(0o077) != 0].len()
print (json.encode({
  name: params["name"], given: json.encode(records.field(params, "arguments"))?, owner: env.get("USR_BRIDGE_OWNER_ID") ?? null,
  generation: env.get("USR_BRIDGE_OWNER_GENERATION") ?? null, exposed,
})?)
"""
const EFFECTS = FAKE + r"""
let effect = json.decode(io.stdin_bytes()?.decode_lossy())?.require(Map[Any])?
let crash = records.text(effect, "text") ?? ""
let admitted = effect["admitted"].require(Map[Any])?
let id = admitted["command_id"].require(Str)?
note("calls", "effect")?
if crash == "crash before" { fail("subagent-bridge: Error: lost\n")? }
records.append(fp"{effect["journal"].require(Str)?}", admitted)?
note("effects", id)?
if crash == "crash after" { fail("subagent-bridge: Error: lost\n")? }
if crash == "wait" { release("effect")? }
print (json.encode({receipt: "accepted", command_id: id})?)
"""
# Under BRIDGE_TEST_COLLIDE the processes that found no journal all wait just before they create it. The server goes on last.
const COLLISION = r"""
proc collide(location: Path) -> Result[Unit, Error] {
  return Ok() when location.name != "commands.jsonl" or !(env.get("BRIDGE_TEST_COLLIDE") is Ok(_))
  let control = fp"{env.get("BRIDGE_TEST_CONTROL")?}"
  let role = if env.get("USR_BRIDGE_OWNER_ID") is Ok(_) { "effect" } else { "server" }
  let _ = (control / f"{role}-{process.current_pid()?}").write_new("")?
  while !(control / f"create-{role}").exists()? { time.sleep(10ms)? }
  Ok()
}
"""
const REPAIRS = r"""note("calls", "repair")?
let given = io.stdin_bytes()?
if given.find(b"hold") != null { release("repair")? }
"""

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let real = fp"{temp}/real"
let faked = fp"{temp}/faked"
var serial = 0

proc fresh(name: Str) -> Path {
  serial += 1
  fp"{temp}/{name}-{serial}"
}

proc new_repository() -> Result[Repository, Error] {
  let root = fresh("repository-with-a-name-long-enough-that-its-socket-path-exceeds-every-platform-limit-for-socket-addresses")
  root.mkdir()?
  let _ = bridge_checkout.git(root, ["init", "-q"])?
  fp"{root}/README".write("original\n")?
  let _ = bridge_checkout.git(root, ["add", "README"])?
  let _ = bridge_checkout.git(root, ["commit", "-qm", "init"])?
  fp"{root}/.git/info/exclude".write("/.work/\n")?
  let lane = fp"{root}/.work/wt/lane"
  lane.parent().mkdir()?
  let _ = bridge_checkout.git(root, ["worktree", "add", "-qb", "lane", lane.display()])?
  Ok(Repository(root:, lane:, directory: fp"{root}/.work/worker-bridge", base: bridge_checkout.git(lane, ["rev-parse", "HEAD"])?))
}

proc serve(checkout: Path, argv: List[Str] = [], extra: Map[Str] = {}, dir: Path = temp, out: Path? = null, err: Path? = null, limit: Int? = null) -> Result[Server, Error] {
  let home = fresh("server")
  home.mkdir()?
  let pipe = fp"{home}/in"
  fs.mkfifo(pipe, 0o600)?
  let reader = unix.open_fd(pipe, nonblock: true)?
  defer { unix.close_fd(reader)? }
  let input = unix.open_fd(pipe, write: true)?
  let given: Map[Str] = {BRIDGE_TEST_CONTROL: home.display(), GIT_CEILING_DIRECTORIES: temp.parent().display(), ...extra}
  let values: Map[Bytes] = {key: bytes.from_text(value) for {key, value} in given}
  let unset = [word for name in bridge_checkout.MARKERS if name not in extra for word in ["-u", name]]
  let limited = if limit == null { [] } else { ["/bin/sh", "-c", f"ulimit -Sn {limit}; exec \"$@\"", "sh"] }
  let child = spawn process.command_argv("/usr/bin/env", ["/usr/bin/env", @unset, @limited, bridge_checkout.launcher(checkout), "mcp", @argv],
                                          cwd: dir, env: values, stdin: pipe, stdout: out ?? fp"{home}/out", stderr: err ?? fp"{home}/err")?
  Ok(Server(child:, input:, home:))
}

# A pipe with no room left. While the returned reader is open and does not read, a write to it waits.
proc full_pipe() -> Result[FullPipe, Error] {
  let location = fresh("full")
  fs.mkfifo(location, 0o600)?
  let reader = unix.open_fd(location, nonblock: true)?
  let writer = unix.open_fd(location, write: true, nonblock: true)?
  for size in [4096, 1] {
    let piece = bytes.from_text("x".repeat(size)?)
    while unix.write_fd(writer, piece) is Ok(_) { }
  }
  unix.close_fd(writer)?
  Ok(FullPipe(location:, reader:))
}

proc send(server: Server, line: Str) -> Result[Unit, Error] {
  unix.write_all_fd(server.input, bytes.from_text(line + "\n"))
}

proc ask(server: Server, id: Int, method: Str, params: Any = {}) -> Result[Unit, Error] {
  send(server, json.encode({jsonrpc: "2.0", id, method, params})?)
}

proc text_of(location: Path) -> Result[Str, Error] {
  if location.exists()? { location.read_text() } else { Ok("") }
}

proc answered(server: Server, id: Int) -> Result[Map[Any]?, Error] {
  let text = text_of(fp"{server.home}/out")?
  for line in text.split("\n") {
    continue when line == "" or !text.ends_with("\n")
    let message = json.decode(line)?.require(Map[Any])?
    if message["id"] == id { return Ok(message) }
  }
  Ok(null)
}

proc reply(server: Server, id: Int) -> Result[Any, Error] {
  for _ in range(1000) {
    let message = answered(server, id)?
    if message != null { return Ok(message) }
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed(f"no reply to {id}: {text_of(fp"{server.home}/err")?}"))
}

proc request(server: Server, id: Int, method: Str, params: Any = {}) -> Result[Any, Error] {
  ask(server, id, method, params)?
  reply(server, id)
}

proc call(server: Server, id: Int, name: Str, given: Any = {}) -> Result[Any, Error] {
  request(server, id, "tools/call", {name, arguments: given})
}

proc result_text(message: Any) -> Result[Str, Error] {
  let entries = json.get(message, ["result", "content"])?.require(List[Any])?
  json.get(entries[0], ["text"])?.require(Str)
}

proc works(label: Str, message: Any) -> Result[Any, Error] {
  let text = result_text(message)?
  xsh_test.lacks(f"{label}: {text}", json.encode(message)?, "\"isError\"")?
  json.decode(text)
}

proc fails(label: Str, message: Any, text: Str) -> Result[Unit, Error] {
  xsh_test.has(label, json.encode(message)?, "\"isError\":true")?
  xsh_test.has(label, result_text(message)?, text)
}

proc finished(label: Str, server: Server, code: Int = 0) -> Result[Unit, Error] {
  xsh_test.same_int(label, xsh_test.reaped([server.child], 20s)?.exit_code()?, code)
}

proc leave(server: Server) -> Result[Unit, Error] {
  unix.close_fd(server.input)?
  finished("exit", server)
}

proc tools_of(message: Any) -> Result[List[Str], Error] {
  Ok([json.get(tool, ["name"])?.require(Str)? for tool in json.get(message, ["result", "tools"])?.require(List[Any])?])
}

proc owner_directory(repository: Repository) -> Path {
  repository.directory / "owner"
}

proc owners(repository: Repository) -> Result[List[Str], Error] {
  return Ok([]) when !owner_directory(repository).exists()?
  Ok([entry.name[..-5] for entry in fs.children(owner_directory(repository))? if entry.name.ends_with(".json") and entry.name != "generation.json"])
}

proc wait_for(label: Str, location: Path, text: Str) -> Result[Unit, Error] {
  for _ in range(1000) {
    return Ok() when text in text_of(location)?
    time.sleep(10ms)?
  }
  xsh_test.has(label, text_of(location)?, text)
}

proc opened(repository: Repository, count: Int) -> Result[List[Str], Error] {
  for _ in range(1000) {
    let found = owners(repository)?
    return Ok(found) when found.len() >= count
    time.sleep(10ms)?
  }
  Err(xsh_test.TestError.Failed(f"fewer than {count} owners in {repository.directory}"))
}

proc owner(checkout: Path, repository: Repository, id: Str, argv: List[Str], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  bridge_checkout.bridge(checkout, ["owner", argv[0], "--repo", repository.root.display(), "--owner", id, @argv[1..]], temp, extra)
}

proc receipt(owned: Owned, argv: List[Str]) -> Result[Str, Error] {
  let ran = owner(faked, owned.repository, owned.id, argv)?
  xsh_test.same_int(f"{argv.join(" ")}: {ran.err}", ran.code, 0)?
  Ok(json.encode(json.decode(ran.out)?)?)
}

proc target_flags(owned: Owned) -> Result[List[Str], Error] {
  Ok(["--job", owned.target["job_id"].require(Str)?, "--run", owned.target["run_id"].require(Str)?, "--generation", json.encode(owned.target["owner_generation"])?])
}

proc commanded(owned: Owned, method: Str, id: Str, text: Str = "") -> Result[Str, Error] {
  let words: List[Str] = match method {
    "steer" => ["--note", text]
    "resume" => ["--feedback", text]
    else => []
  }
  receipt(owned, [method, @target_flags(owned)?, "--command", id, @words])
}

pure accepted(id: Str) -> Str {
  "{\"command_id\":\"" + id + "\",\"receipt\":\"accepted\"}"
}

pure uncertain(id: Str) -> Str {
  "{\"command_id\":\"" + id + "\",\"receipt\":\"uncertain\"}"
}

pure rejected(reason: Str) -> Str {
  "{\"reason\":\"" + reason + "\",\"receipt\":\"rejected\"}"
}

proc write_session(repository: Repository, digit: Int, owner: Any) -> Result[Str, Error] {
  let id = f"usrw_01234567-89ab-cdef-0123-45678900000{digit}"
  let pin = {model: "gpt-6.1-terra", effort: "high"}
  var record: Map[Any] = {
    schema_version: 5, id, cwd: repository.lane.display(), title: "Lane", task: "Do the task", tier: "worker",
    scope: {base_revision: repository.base, writable_paths: ["README"], acceptance_proof: "Run the check", attempt_limit: 2, stop_on: "Scope change"},
    plan: {kind: "codex-last", pi: [{providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high"}], codex: pin}, attempts: 1,
    execution: {kind: "process", executor: "codex", selection: pin,
                run: {pid: 1, output: f"{repository.directory}/{digit}.ndjson", errors: f"{repository.directory}/{digit}.stderr", started_at: "2026-11-09T00:00:00.000Z"}},
  }
  if owner != null { record["owner"] = owner }
  fp"{repository.directory}/{digit}.ndjson".write("{\"type\":\"thread.started\",\"thread_id\":\"thread\"}\n")?
  (repository.directory / f"{id}.json").write(json.encode(record)?)?
  Ok(id)
}

proc owned(out: Path? = null, extra: Map[Str] = {}) -> Result[Owned, Error] {
  let repository = new_repository()?
  let server = serve(faked, ["--repo", repository.root.display()], extra, out:)?
  let id = opened(repository, 1)?[0]
  let job = write_session(repository, 1, {owner_id: id, owner_generation: 1})?
  let ran = owner(faked, repository, id, ["jobs"])?
  let listed = json.decode(ran.out)?.require(List[Any])?
  xsh_test.same_int(f"jobs: {ran.out}{ran.err}", listed.len(), 1)?
  let target: Map[Any] = {job_id: job, run_id: json.get(listed[0], ["run_id"])?, owner_generation: 1}
  Ok(Owned(server:, repository:, id:, target:))
}

proc the_server_answers_the_mcp_handshake() -> Result[Unit, Error] {
  let server = serve(real)?
  let started = request(server, 1, "initialize", {protocolVersion: "2025-06-18", capabilities: {}, clientInfo: {name: "test", version: "1"}})?
  xsh_test.same("protocol", json.encode(json.get(started, ["result", "protocolVersion"])?)?, "\"2025-06-18\"")?
  send(server, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}")?
  xsh_test.same("ping", json.encode(json.get(request(server, 2, "ping")?, ["result"])?)?, "{}")?
  xsh_test.same("tools", tools_of(request(server, 3, "tools/list")?)?.join(" "), TOOLS.join(" "))?
  xsh_test.has("unknown tool", json.encode(call(server, 4, "arbitrary_shell")?)?, "\"code\":-32602")?
  xsh_test.has("unknown method", json.encode(request(server, 5, "resources/list")?)?, "\"code\":-32601")?
  leave(server)?
  xsh_test.same("stderr", text_of(fp"{server.home}/err")?, "")
}

proc bad_lines_do_not_stop_the_server() -> Result[Unit, Error] {
  let oversized = "x".repeat(4200000)?
  let lines = ["not json", "[]", "{\"id\":7,\"method\":\"ping\"}", oversized, "{\"jsonrpc\":\"2.0\",\"id\":\"a\u{2028}b\",\"method\":\"ping\"}", "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"ping\"}"]
  let control = fresh("bad")
  control.mkdir()?
  let ran = xsh_test.exec([bridge_checkout.launcher(faked), "mcp"], temp, {BRIDGE_TEST_CONTROL: control.display()}, bridge_checkout.MARKERS, lines.join("\n"))?
  xsh_test.same_int(ran.err, ran.code, 0)?
  xsh_test.same("replies", ran.out, "{\"jsonrpc\":\"2.0\",\"id\":\"a\u{2028}b\",\"result\":{}}\n{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":{}}\n")?
  xsh_test.same("complaints", ran.err, "subagent-bridge: invalid MCP JSON\nsubagent-bridge: oversized MCP request\n")
}

proc complaints_that_nobody_reads_do_not_stop_the_server() -> Result[Unit, Error] {
  let errors = full_pipe()?
  let server = serve(faked, err: errors.location)?
  send(server, "not json")?
  xsh_test.same("ping", json.encode(json.get(request(server, 1, "ping")?, ["result"])?)?, "{}")?
  leave(server)?
  unix.close_fd(errors.reader)
}

proc a_bridge_that_is_off_is_inert() -> Result[Unit, Error] {
  let bare = fresh("bare")
  bridge_checkout.install(source, bare)?
  fp"{bare}/tools/subagent-bridge/src/owner_effect.xsh".remove()?
  for entry in [Inert(enabled: false, extra: {}, text: "subagent-bridge is disabled"), Inert(enabled: true, extra: {USR_DELEGATION: "native"}, text: "USR_DELEGATION=native")] {
    bridge_checkout.set_bridge(bare, entry.enabled)?
    let repository = new_repository()?
    let server = serve(bare, ["--repo", repository.root.display()], entry.extra, repository.root)?
    xsh_test.same_int("tools", tools_of(request(server, 1, "tools/list")?)?.len(), 0)?
    fails(entry.text, call(server, 2, "worker_start", {cwd: repository.lane.display()})?, entry.text)?
    fails(entry.text, call(server, 3, "worker_status")?, entry.text)?
    leave(server)?
    xsh_test.same("stderr", text_of(fp"{server.home}/err")?, "")?
    xsh_test.expect(!repository.directory.exists()?, f"{entry.text}: the server made a state directory")?
  }
  Ok()
}

proc native_parents_are_refused() -> Result[Unit, Error] {
  let markers: List[Map[Str]] = [
    {USR_NATIVE_PARENT: "opencode"}, {USR_NATIVE_PARENT: "unknown-parent", USR_SCOPED_WORKER: "1"}, {USR_DEVIN_NATIVE: "1", AI_AGENT: "codex_1.0_agent"},
  ]
  for marker in markers {
    for argv in [["mcp"], ["owner"], ["owner", "hello"], ["owner", "resume"]] {
      let ran = bridge_checkout.bridge(faked, argv, temp, marker)?
      xsh_test.same_int(argv.join(" "), ran.code, 1)?
      xsh_test.same("stdout", ran.out, "")?
      xsh_test.has("stderr", ran.err, "sessions cannot use subagent-bridge")?
    }
  }
  Ok()
}

proc the_switch_is_read_at_every_call() -> Result[Unit, Error] {
  let switched = fresh("switched")
  bridge_checkout.install(source, switched)?
  let server = serve(switched)?
  let given = {cwd: "/no-worktree", tier: "worker"}
  fails("on", call(server, 1, "worker_model_check", given)?, "not a Git worktree: /no-worktree")?
  bridge_checkout.set_bridge(switched, false)?
  xsh_test.same_int("off", tools_of(request(server, 2, "tools/list")?)?.len(), 0)?
  fails("off", call(server, 3, "worker_model_check", given)?, "subagent-bridge is disabled")?
  bridge_checkout.set_bridge(switched, true)?
  xsh_test.same_int("on again", tools_of(request(server, 4, "tools/list")?)?.len(), TOOLS.len())?
  fails("on again", call(server, 5, "worker_model_check", given)?, "not a Git worktree: /no-worktree")?
  leave(server)
}

proc each_call_runs_the_current_source() -> Result[Unit, Error] {
  let edited = fresh("edited")
  bridge_checkout.install(source, edited)?
  let program = fp"{edited}/tools/subagent-bridge/src/cli.xsh"
  let server = serve(edited)?
  for word in ["first", "second"] {
    program.write(f"print \"\\\"{word}\\\"\"\n")?
    xsh_test.same(word, json.encode(works(word, call(server, serial, "worker_status", {session_id: "usrw_1"})?)?)?, f"\"{word}\"")?
    serial += 1
  }
  leave(server)
}

proc failures_carry_the_reported_message() -> Result[Unit, Error] {
  let server = serve(faked)?
  let failed = call(server, 1, "fail", {brief: "private brief"})?
  fails("fail", failed, "Error: first line")?
  xsh_test.same("fail", result_text(failed)?, "Error: first line\nsecond line")?
  let silent = call(server, 2, "silent", {brief: "private brief"})?
  xsh_test.same("silent", result_text(silent)?, "Error: the bridge call ended without a result or a message")?
  xsh_test.has("absent", json.encode(call(server, 3, "absent")?)?, "\"message\":\"Unknown tool\"")?
  leave(server)
}

proc a_slow_call_blocks_nothing() -> Result[Unit, Error] {
  let server = serve(faked)?
  ask(server, 1, "tools/call", {name: "slow"})?
  let _ = works("quick", call(server, 2, "quick")?)?
  let _ = request(server, 3, "ping")?
  xsh_test.expect(answered(server, 1)? == null, "the slow call ended early")?
  fp"{server.home}/slow".write("")?
  let _ = works("slow", reply(server, 1)?)?
  leave(server)
}

proc a_stopped_server_finishes_its_calls() -> Result[Unit, Error] {
  for signalled in [true, false] {
    let repository = new_repository()?
    let server = serve(faked, ["--repo", repository.root.display()])?
    let id = opened(repository, 1)?[0]
    ask(server, 2, "tools/call", {name: "slow"})?
    wait_for("dispatch", fp"{server.home}/calls", "dispatch")?
    if signalled { xsh_test.send_signal(server.child.pid, "TERM")? }
    unix.close_fd(server.input)?
    let discovery = owner_directory(repository) / f"{id}.json"
    for _ in range(500) {
      break when !discovery.exists()?
      time.sleep(10ms)?
    }
    xsh_test.expect(!discovery.exists()?, "a stopping server can still be discovered")?
    xsh_test.running("the server", server.child)?
    fp"{server.home}/slow".write("")?
    finished("exit", server)?
    let _ = works("slow", reply(server, 2)?)?
    xsh_test.expect(!(owner_directory(repository) / f"{id}.sock").exists()?, "the socket is still there")?
  }
  Ok()
}

proc a_call_gets_its_owner() -> Result[Unit, Error] {
  let repository = new_repository()?
  let server = serve(faked)?
  for given in [{cwd: "/no-worktree"}, {}] {
    serial += 1
    let foreign = works("foreign", call(server, serial, "quick", given)?)?
    xsh_test.same("no owner", json.encode(json.get(foreign, ["owner"])?)?, "null")?
  }
  let seen = works("owned", call(server, 1, "quick", {cwd: repository.lane.display()})?)?
  let id = owners(repository)?[0]
  xsh_test.same("owner", json.get(seen, ["owner"])?.require(Str)?, id)?
  xsh_test.same("generation", json.get(seen, ["generation"])?.require(Str)?, "1")?
  leave(server)
}

proc same_tree(label: Str, before: List[Str], after: List[Str]) -> Result[Unit, Error] {
  xsh_test.same(label, after.join("\n"), before.join("\n"))
}

proc tree(location: Path) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for name in [entry.name for entry in fs.children(location)?] |> sort() {
    let place = location / name
    let entry = fs.stat(place)?
    if entry.kind == "dir" {
      found += [f"{place}", @tree(place)?]
    } else if entry.kind == "file" {
      found += [f"{place} {place.read_bytes()?.sha256().hex()}"]
    } else {
      found += [f"{place}"]
    }
  }
  Ok(found)
}

proc an_owner_serves_only_its_jobs() -> Result[Unit, Error] {
  let owned = owned()?
  let directory = owner_directory(owned.repository)
  let socket = directory / f"{owned.id}.sock"
  xsh_test.expect(socket.display().byte_len() > 107, "the socket path is short")?
  for entry in [{place: directory, mode: 0o700}, {place: socket, mode: 0o600}, {place: directory / f"{owned.id}.json", mode: 0o600}] {
    xsh_test.same_int(entry.place.display(), fs.stat(entry.place)?.mode.bit_and(0o777), entry.mode)?
  }
  let _ = write_session(owned.repository, 2, null)?
  let _ = write_session(owned.repository, 3, {owner_id: "01234567-89ab-cdef-0123-456789000099", owner_generation: 1})?
  let _ = write_session(owned.repository, 4, {owner_id: owned.id, owner_generation: 2})?
  let before = tree(owned.repository.directory)?
  xsh_test.same("hello", receipt(owned, ["hello"])?,
                "{\"capabilities\":[\"status\",\"steer\",\"interrupt\",\"resume\"],\"owner_generation\":1,\"owner_id\":\"" + owned.id + "\",\"owner_protocol\":1}")?
  let jobs = json.decode(receipt(owned, ["jobs"])?)?.require(List[Any])?
  xsh_test.same_int("jobs", jobs.len(), 1)?
  xsh_test.same("job", json.get(jobs[0], ["job_id"])?.require(Str)?, owned.target["job_id"].require(Str)?)?
  let status = json.decode(receipt(owned, ["status", @target_flags(owned)?])?)?
  for name in ["job_id", "run_id"] { xsh_test.same(name, json.get(status, [name])?.require(Str)?, owned.target[name].require(Str)?)? }
  let stale = {...owned, target: owned.target.set("run_id", "run_0")}
  xsh_test.same("stale status", receipt(stale, ["status", @target_flags(stale)?])?, rejected("stale-target"))?
  xsh_test.same("unknown command", receipt(owned, ["command", "--command", "none"])?, rejected("unknown-command"))?
  same_tree("read-only methods", before, tree(owned.repository.directory)?)?
  for method in ["steer", "interrupt", "resume"] {
    for target in [owned.target.set("run_id", "run_0"), owned.target.set("owner_generation", 2), owned.target.set("job_id", "usrw_01234567-89ab-cdef-0123-456789000003")] {
      serial += 1
      xsh_test.same(method, commanded({...owned, target}, method, f"stale-{serial}", "text")?, rejected("stale-target"))?
    }
  }
  xsh_test.same("effects", text_of(fp"{owned.server.home}/effects")?, "")?
  leave(owned.server)
}

proc connect(owned: Owned) -> Result[Int, Error] {
  unix.connect_stream(owner_directory(owned.repository) / f"{owned.id}.sock", 5s)
}

proc received(fd: Int) -> Result[Str, Error] {
  xsh_test.expect(unix.poll_fds([{fd, events: ["readable"]}], timeout: 10s)? != [], "no answer")?
  unix.read_fd(fd, 65536)?.utf8()
}

proc raw(owned: Owned, line: Str) -> Result[Str, Error] {
  let fd = connect(owned)?
  defer { unix.close_fd(fd)? }
  unix.write_all_fd(fd, bytes.from_text(line + "\n"))?
  received(fd)
}

pure steer(owned: Owned, id: Str, note: Str) -> Result[Str, Error] {
  json.encode({jsonrpc: "2.0", id: 1, method: "steer", params: {target: owned.target, command_id: id, note}})
}

proc bad_owner_requests_are_refused() -> Result[Unit, Error] {
  let owned = owned()?
  let target = json.encode(owned.target)?
  for entry in [
    {line: "{not json", code: -32700}, {line: "[]", code: -32600}, {line: r"""{"jsonrpc":"1.0","id":1,"method":"hello"}""", code: -32600},
    {line: r"""{"jsonrpc":"2.0","id":2,"method":"hello","extra":1}""", code: -32600}, {line: r"""{"jsonrpc":"2.0","method":"hello"}""", code: -32600},
    {line: r"""{"jsonrpc":"2.0","id":3,"method":"adopt"}""", code: -32601}, {line: r"""{"jsonrpc":"2.0","id":4,"method":"hello","params":{"force":true}}""", code: -32602},
    {line: "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"steer\",\"params\":{\"target\":" + target + ",\"command_id\":\"c\",\"note\":\"n\",\"extra\":true}}", code: -32602},
    {line: "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"steer\",\"params\":{\"target\":" + target + ",\"command_id\":\"../c\",\"note\":\"n\"}}", code: -32602},
    {line: "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"steer\",\"params\":{\"target\":" + target + ",\"command_id\":\"c\",\"note\":\" \"}}", code: -32602},
    {line: r"""{"jsonrpc":"2.0","id":8,"method":"status","params":{"target":{"job_id":"j","run_id":"r","owner_generation":1,"extra":1}}}""", code: -32602},
  ] {
    xsh_test.has(entry.line, raw(owned, entry.line)?, f"\"code\":{entry.code}")?
  }
  xsh_test.same("effects", text_of(fp"{owned.server.home}/effects")?, "")?
  leave(owned.server)
}

proc a_command_runs_once() -> Result[Unit, Error] {
  let owned = owned()?
  let effects = fp"{owned.server.home}/effects"
  for method in ["steer", "interrupt", "resume"] {
    xsh_test.same(method, commanded(owned, method, method, "text")?, accepted(method))?
    xsh_test.same(f"{method} again", commanded(owned, method, method, "text")?, accepted(method))?
    xsh_test.same(f"{method} receipt", receipt(owned, ["command", "--command", method])?, accepted(method))?
  }
  xsh_test.same("effects", text_of(effects)?, "steer\ninterrupt\nresume\n")?
  xsh_test.same("another note", commanded(owned, "steer", "steer", "other")?, rejected("command-id-conflict"))?
  xsh_test.same("another method", commanded(owned, "resume", "steer", "text")?, rejected("command-id-conflict"))?

  let line = json.encode({jsonrpc: "2.0", id: 1, method: "steer", params: {target: owned.target, command_id: "joined", note: "wait"}})? + "\n"
  let socket = owner_directory(owned.repository) / f"{owned.id}.sock"
  let clients = [unix.connect_stream(socket, 5s)? for _ in range(3)]
  defer { for fd in clients { unix.close_fd(fd)? } }
  for fd in clients { unix.write_all_fd(fd, bytes.from_text(line))? }
  wait_for("effect", effects, "joined")?
  xsh_test.same("in flight", receipt(owned, ["command", "--command", "joined"])?, "{\"command_id\":\"joined\",\"receipt\":\"pending\"}")?
  xsh_test.same("conflict in flight", commanded(owned, "steer", "joined", "other")?, rejected("command-id-conflict"))?
  fp"{owned.server.home}/effect".write("")?
  for fd in clients {
    xsh_test.expect(unix.poll_fds([{fd, events: ["readable"]}], timeout: 10s)? != [], "a joined request got no answer")?
    xsh_test.same("joined", json.encode(json.get(json.decode(unix.read_fd(fd, 65536)?.utf8()?)?, ["result"])?)?, accepted("joined"))?
  }
  xsh_test.same("effects", text_of(effects)?, "steer\ninterrupt\nresume\njoined\n")?
  leave(owned.server)
}

proc a_crash_is_uncertain_only_after_admission() -> Result[Unit, Error] {
  let owned = owned()?
  for _ in range(2) {
    xsh_test.same("before", commanded(owned, "steer", "before", "crash before")?, rejected("rejected"))?
    xsh_test.same("after", commanded(owned, "steer", "after", "crash after")?, uncertain("after"))?
  }
  xsh_test.same("effects", text_of(fp"{owned.server.home}/effects")?, "after\n")?
  leave(owned.server)
}

proc a_new_server_never_replays() -> Result[Unit, Error] {
  let owned = owned()?
  xsh_test.same("done", commanded(owned, "steer", "done", "text")?, accepted("done"))?
  let line = json.encode({jsonrpc: "2.0", id: 1, method: "steer", params: {target: owned.target, command_id: "lost", note: "wait"}})? + "\n"
  let client = unix.connect_stream(owner_directory(owned.repository) / f"{owned.id}.sock", 5s)?
  defer { unix.close_fd(client)? }
  unix.write_all_fd(client, bytes.from_text(line))?
  wait_for("effect", fp"{owned.server.home}/effects", "lost")?
  xsh_test.send_signal(owned.server.child.pid, "KILL")?
  let _ = xsh_test.reaped([owned.server.child], 10s)?
  fp"{owned.server.home}/effect".write("")?

  let server = serve(faked, ["--repo", owned.repository.root.display()])?
  let _ = request(server, 1, "ping")?
  let id = [found for found in opened(owned.repository, 2)? if found != owned.id][0]
  let next = {...owned, server, id}
  xsh_test.has("hello", receipt(next, ["hello"])?, "\"owner_generation\":2")?
  xsh_test.same("lost", receipt(next, ["command", "--command", "lost"])?, uncertain("lost"))?
  xsh_test.same("lost again", commanded(next, "steer", "lost", "wait")?, uncertain("lost"))?
  xsh_test.same("done again", commanded(next, "steer", "done", "text")?, accepted("done"))?
  xsh_test.same("old target", commanded(next, "steer", "new", "text")?, rejected("stale-target"))?
  xsh_test.same("effects", text_of(fp"{server.home}/effects")?, "")?
  leave(server)
}

# Servers that start together in a new repository all race to create its directories, so one round can pass by luck.
proc owners_of_one_repository_count_up() -> Result[Unit, Error] {
  for _ in range(8) { count_up()? }
  Ok()
}

proc count_up() -> Result[Unit, Error] {
  let repository = new_repository()?
  let servers = [serve(faked, ["--repo", repository.root.display()])? for _ in range(6)]
  for server in servers { let _ = request(server, 1, "ping")? }
  let generations = [json.get(json.read(owner_directory(repository) / f"{id}.json")?, ["owner_generation"])?.require(Int)? for id in opened(repository, 6)?]
  xsh_test.same("generations", [f"{generation}" for generation in generations |> sort()].join(" "), "1 2 3 4 5 6")?
  for server in servers { leave(server)? }
  Ok()
}

proc the_owner_client_checks_its_flags() -> Result[Unit, Error] {
  let owned = owned()?
  let place = ["--repo", owned.repository.root.display(), "--owner", owned.id]
  let target = target_flags(owned)?
  for entry in [
    {argv: ["adopt"], text: "usage: subagent-bridge owner"}, {argv: ["hello"], text: "Missing required repo flag"},
    {argv: ["hello", "--repo", temp.display()], text: "Missing required owner flag"}, {argv: ["hello", @place, "--note", "x"], text: "Unknown flag: --note"},
    {argv: ["hello", @place, "extra"], text: "Unexpected argument: extra"}, {argv: ["hello", @place, "--timeout"], text: "Missing value for --timeout"},
    {argv: ["hello", @place, "--timeout", "0"], text: "Invalid --timeout"}, {argv: ["hello", @place, @place], text: "Duplicate flag: --repo"},
    {argv: ["status", @place], text: "Missing required job_id flag"}, {argv: ["status", @place, @target, "--job-id", "x"], text: "Conflicting flags"},
    {argv: ["steer", @place, @target, "--command", "c"], text: "Missing required --note"},
    {argv: ["steer", @place, @target, "--command", "c", "--note", "a", "--note-file", "b"], text: "not both"},
    {argv: ["hello", "--repo", owned.repository.root.display(), "--owner", "../x"], text: "Invalid owner_id"},
  ] {
    let ran = bridge_checkout.bridge(faked, ["owner", @entry.argv], temp)?
    xsh_test.same_int(entry.argv.join(" "), ran.code, 1)?
    xsh_test.same("stdout", ran.out, "")?
    xsh_test.has(entry.argv.join(" "), ran.err, entry.text)?
  }
  let note = fresh("note")
  note.write("from a file")?
  xsh_test.same("note file", receipt(owned, ["steer", @target, "--command", "file", "--note-file", note.display()])?, accepted("file"))?
  let discovery = owner_directory(owned.repository) / f"{owned.id}.json"
  let known = discovery.read_text()?
  discovery.write(known.replace("\"owner_protocol\":1", with: "\"owner_protocol\":99"))?
  xsh_test.has("protocol", owner(faked, owned.repository, owned.id, ["hello"])?.err, "Unsupported owner_protocol: 99")?
  discovery.write(known)?
  leave(owned.server)
}

proc native_sessions_only_observe_and_interrupt() -> Result[Unit, Error] {
  let owned = owned()?
  let target = target_flags(owned)?
  let native: Map[Str] = {USR_DELEGATION: "native"}
  for entry in [{argv: ["hello"], code: 0}, {argv: ["jobs"], code: 0}, {argv: ["status", @target], code: 0}, {argv: ["interrupt", @target, "--command", "stop"], code: 0},
                {argv: ["command", "--command", "stop"], code: 0}, {argv: ["steer", "--note-file", "/nonexistent"], code: 1},
                {argv: ["resume", "--feedback-file", "/nonexistent"], code: 1}] {
    let ran = owner(faked, owned.repository, owned.id, entry.argv, native)?
    xsh_test.same_int(f"{entry.argv[0]}: {ran.err}", ran.code, entry.code)?
    if entry.code != 0 { xsh_test.has(entry.argv[0], ran.err, "USR_DELEGATION=native")? }
  }
  leave(owned.server)
}

proc a_broken_journal_fails_only_its_command() -> Result[Unit, Error] {
  let owned = owned()?
  let other = new_repository()?
  let _ = works("other repository", call(owned.server, 2, "quick", {cwd: other.lane.display()})?)?
  let neighbour = {...owned, repository: other, id: opened(other, 1)?[0]}
  ask(owned.server, 3, "tools/call", {name: "slow"})?
  let journal = owner_directory(owned.repository) / owned.id / "commands.jsonl"
  let effects = fp"{owned.server.home}/effects"

  journal.mkdir()?
  xsh_test.has("unreadable", raw(owned, steer(owned, "unreadable", "text")?)?, "\"code\":-32603")?
  xsh_test.has("unreadable", receipt(neighbour, ["hello"])?, neighbour.id)?
  journal.remove()?
  journal.parent().chmod(0o500)?
  let refused = raw(owned, steer(owned, "unwritable", "text")?)?
  xsh_test.has("unwritable", refused, "\"code\":-32603")?
  xsh_test.has("unwritable", refused, "unwritable")?
  journal.parent().chmod(0o700)?
  xsh_test.same("no effect", text_of(effects)?, "")?
  xsh_test.same("repaired", commanded(owned, "steer", "repaired", "text")?, accepted("repaired"))?

  let client = connect(owned)?
  defer { unix.close_fd(client)? }
  unix.write_all_fd(client, bytes.from_text(steer(owned, "removed", "wait")? + "\n"))?
  wait_for("effect", effects, "removed")?
  owned.repository.directory.remove()?
  fp"{owned.server.home}/effect".write("")?
  let lost = received(client)?
  xsh_test.has("removed", lost, "\"code\":-32603")?
  xsh_test.has("the receipt is still told", lost, "\\\"receipt\\\":\\\"accepted\\\"")?
  xsh_test.has("the receipt is still told", text_of(fp"{owned.server.home}/err")?, "\"receipt\":\"accepted\"")?
  unix.write_all_fd(client, bytes.from_text(steer(owned, "later", "text")? + "\n"))?
  xsh_test.has("later", received(client)?, "\"id\":1")?
  xsh_test.has("neighbour", receipt(neighbour, ["hello"])?, neighbour.id)?
  fp"{owned.server.home}/slow".write("")?
  let _ = works("slow", reply(owned.server, 3)?)?
  leave(owned.server)
}

proc a_held_generation_blocks_only_its_call() -> Result[Unit, Error] {
  let repository = new_repository()?
  let lock = owner_directory(repository) / "generation.lock"
  lock.mkdir()?
  let server = serve(faked)?
  ask(server, 1, "tools/call", {name: "quick", arguments: {cwd: repository.lane.display()}})?
  let _ = works("another call", call(server, 2, "quick", {cwd: temp.display()})?)?
  let _ = request(server, 3, "ping")?
  xsh_test.expect(answered(server, 1)? == null, "the call did not wait for the lock")?
  fs.set_times(lock, mtime_sec: 946684800)?
  xsh_test.same("generation", json.get(works("abandoned lock", reply(server, 1)?)?, ["generation"])?.require(Str)?, "1")?
  xsh_test.expect(!lock.exists()?, "the lock is still there")?

  let second = serve(faked)?
  with _held = fs.lock(owner_directory(repository) / "generation.flock", mode: 0o600)? {
    ask(second, 1, "tools/call", {name: "quick", arguments: {cwd: repository.lane.display()}})?
    let _ = request(second, 2, "ping")?
    xsh_test.expect(answered(second, 1)? == null, "the call did not wait for the other owner")?
  }?
  xsh_test.same("generation", json.get(works("released lock", reply(second, 1)?)?, ["generation"])?.require(Str)?, "2")?
  leave(second)?
  leave(server)
}

proc a_lost_scratch_directory_is_not_missed() -> Result[Unit, Error] {
  let place = fresh("scratch")
  place.mkdir()?
  let repository = new_repository()?
  let server = serve(faked, ["--repo", repository.root.display()], {TMPDIR: place.display()})?
  let _ = opened(repository, 1)?
  ask(server, 1, "tools/call", {name: "slow"})?
  wait_for("slow", fp"{server.home}/calls", "--bridge-dispatch")?
  xsh_test.same_int("files a cleaner could remove", [entry for entry in fs.children(place)?].len(), 0)?
  place.remove()?
  fp"{server.home}/slow".write("")?
  let _ = works("slow", reply(server, 1)?)?
  let seen = works("next", call(server, 2, "quick", {cwd: repository.lane.display()})?)?
  xsh_test.same("files others can read", json.encode(json.get(seen, ["exposed"])?)?, "0")?
  leave(server)
}

proc told(server: Server, id: Str) -> Result[Str, Error] {
  for _ in range(500) {
    for line in text_of(fp"{server.home}/out")?.split("\n") { return Ok(line) when line.starts_with("{\"jsonrpc\":\"2.0\",\"id\":" + id + ",") and line.ends_with("}") }
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed(f"no reply to {id}: {text_of(fp"{server.home}/err")?}"))
}

# XSH's JSON reader refuses all of these except the last; a JavaScript client can send each of them.
proc every_request_gets_an_answer() -> Result[Unit, Error] {
  let nested = "[".repeat(300)? + "]".repeat(300)?
  let values = ["\"cut \\ud83d\"", "1e400", "12345678901234567890", nested, "1, \"note\": 2", "\"\\u0000\""]
  for checkout in [real, faked] {
    let server = serve(checkout)?
    for index in range(values.len()) {
      send(server, "{\"jsonrpc\":\"2.0\",\"id\":" + f"{index}" + ",\"method\":\"tools/call\",\"params\":{\"name\":\"worker_status\",\"arguments\":{\"cwd\":\"/no-worktree\",\"note\":" + values[index] + "}}}")?
      xsh_test.has(values[index], told(server, f"{index}")?, "\"content\"")?
    }
    send(server, r"""{"jsonrpc":"2.0","id":"\ud83d","method":"ping"}""")?
    let _ = told(server, "\"\\ud83d\"")?
    send(server, r"""{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"\ud83d","arguments":"none"}}""")?
    let _ = told(server, "8")?
    send(server, r"""{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"worker_status","arguments":{"cwd":"a\u0000b"}}}""")?
    let _ = told(server, "7")?
    if checkout == faked { xsh_test.has("the text arrives in whole characters", told(server, "0")?, "cut \u{fffd}")? }
    leave(server)?
    xsh_test.same("stderr", text_of(fp"{server.home}/err")?, "")?
  }
  Ok()
}

proc cancel(server: Server, id: Int, more: Str = "") -> Result[Unit, Error] {
  send(server, r"""{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":""" + f"{id}{more}" + "}}")
}

proc started(server: Server) -> Result[Int, Error] {
  Ok([line for line in text_of(fp"{server.home}/calls")?.split("\n") if line == "--bridge-dispatch"].len())
}

proc all_places_taken(server: Server) -> Result[Unit, Error] {
  for _ in range(500) {
    return Ok() when started(server)? >= 24
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed(f"only {started(server)?} calls started"))
}

# The server holds 24 calls and 256 more wait.
proc waiting_calls_delay_nothing_else() -> Result[Unit, Error] {
  let owned = owned()?
  let server = owned.server
  for id in range(100, 124) { ask(server, id, "tools/call", {name: "slow"})? }
  all_places_taken(server)?
  for id in range(124, 381) { ask(server, id, "tools/call", {name: "slow"})? }
  let refused = reply(server, 380)?.require(Map[Any])?
  xsh_test.has("a full queue", json.encode(refused["error"])?, "Too many requests are waiting")?
  let _ = request(server, 2, "ping")?
  let _ = works("cancel", call(server, 3, "worker_cancel")?)?
  xsh_test.same("steer", commanded(owned, "steer", "busy", "text")?, accepted("busy"))?
  let idle = [connect(owned)? for _ in range(40)]
  defer { for fd in idle { unix.close_fd(fd)? } }
  xsh_test.has("hello", receipt(owned, ["hello"])?, owned.id)?
  for id in range(140, 380) { cancel(server, id)? }
  let _ = request(server, 4, "ping")?
  fp"{server.home}/slow".write("")?
  for id in range(100, 140) { let _ = works(f"{id}", reply(server, id)?)? }
  leave(server)?
  xsh_test.same_int("calls", started(server)?, 41)
}

proc a_burst_for_one_repository_waits_for_places() -> Result[Unit, Error] {
  let repository = new_repository()?
  let server = serve(faked)?
  for id in range(100, 140) { ask(server, id, "tools/call", {name: "slow", arguments: {cwd: repository.lane.display()}})? }
  all_places_taken(server)?
  time.sleep(300ms)?
  let _ = request(server, 1, "ping")?
  xsh_test.same_int("calls at once", started(server)?, 24)?
  fp"{server.home}/slow".write("")?
  for id in range(100, 140) { let _ = works(f"{id}", reply(server, id)?)? }
  leave(server)
}

proc shut_down(server: Server, id: Int) -> Result[Unit, Error] {
  xsh_test.has(f"{id}", json.encode(reply(server, id)?)?, "The server is shutting down")
}

proc queued_calls_are_dropped() -> Result[Unit, Error] {
  for reason in ["cancelled", "input", "signal", "lost client"] {
    let out = fresh("out")
    fs.mkfifo(out, 0o600)?
    let reader = unix.open_fd(out, nonblock: true)?
    let server = serve(faked, out: if reason == "lost client" { out } else { null })?
    for id in range(100, 126) { ask(server, id, "tools/call", {name: "slow"})? }
    all_places_taken(server)?
    match reason {
      "cancelled" => {
        cancel(server, 124)?
        cancel(server, 125, r""", "reason": "cut \ud83d" """)?
        wait_for("the odd line", fp"{server.home}/calls", "repair")?
        time.sleep(300ms)?
        let _ = request(server, 1, "ping")?
      }
      "input" => unix.close_fd(server.input)?
      "signal" => xsh_test.send_signal(server.child.pid, "TERM")?
      else => {
        unix.close_fd(reader)?
        ask(server, 1, "ping")?
        wait_for("lost reply", fp"{server.home}/err", "a reply was lost")?
      }
    }
    if reason in ["input", "signal"] { for id in [124, 125] { shut_down(server, id)? } }
    fp"{server.home}/slow".write("")?
    if reason != "lost client" { for id in range(100, 124) { let _ = works(f"{reason} {id}", reply(server, id)?)? } }
    if reason == "cancelled" { leave(server)? } else { finished(reason, server)? }
    xsh_test.same_int(f"calls started: {reason}", started(server)?, 24)?
    if reason == "cancelled" { xsh_test.expect(answered(server, 124)? == null and answered(server, 125)? == null, "a cancelled call got a reply")? }
  }
  Ok()
}

# The preparation of the repository waits for a lock, so its calls have not started.
proc held_calls_are_dropped() -> Result[Unit, Error] {
  let repository = new_repository()?
  let lock = owner_directory(repository) / "generation.lock"
  lock.mkdir()?
  let server = serve(faked)?
  for id in [1, 2] { ask(server, id, "tools/call", {name: "quick", arguments: {cwd: repository.lane.display()}})? }
  cancel(server, 1)?
  let _ = request(server, 3, "ping")?
  xsh_test.send_signal(server.child.pid, "TERM")?
  lock.remove()?
  shut_down(server, 2)?
  finished("exit", server)?
  xsh_test.expect(answered(server, 1)? == null, "a cancelled call got a reply")?
  xsh_test.expect(!fp"{server.home}/calls".exists()?, "a dropped call started")?
  unix.close_fd(server.input)
}

proc a_killed_server_s_scratch_directories_are_removed() -> Result[Unit, Error] {
  let place = fresh("scratch")
  let gone = serve(faked)?
  leave(gone)?
  let identity = "00000000-0000-4000-8000-000000000001-7"
  let abandoned = f"subagent-bridge-{gone.child.pid}-{identity}"
  let kept = [f"subagent-bridge-{process.current_pid()?}-{identity}", f"subagent-bridge-{gone.child.pid}-notes"]
  for name in kept + [abandoned] {
    (place / name).mkdir()?
    (place / name / "out").write("")?
  }
  let server = serve(faked, extra: {TMPDIR: place.display()})?
  let _ = works("call", call(server, 1, "quick")?)?
  xsh_test.expect(!(place / abandoned).exists()?, "the directory of a dead server is still there")?
  for name in kept { xsh_test.expect((place / name / "out").exists()?, f"{name} is gone")? }
  leave(server)
}

proc counted(label: Str, server: Server, name: Str, line: Str, count: Int) -> Result[Unit, Error] {
  var seen = 0
  for _ in range(1000) {
    seen = [found for found in text_of(fp"{server.home}/{name}")?.split("\n") if found.starts_with(line)].len()
    return Ok() when seen >= count
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed(f"{label}: {seen} of {count} started: {text_of(fp"{server.home}/err")?}"))
}

proc creators(server: Server, role: Str, count: Int) -> Result[Unit, Error] {
  for _ in range(1000) {
    return Ok() when [entry for entry in fs.children(server.home)? if entry.name.starts_with(f"{role}-")].len() == count
    time.sleep(10ms)?
  }
  Err(xsh_test.TestError.Failed(f"no {count} creators of the journal: {role}"))
}

# Two effects and the server, which journals a refusal, all find no journal before any of them creates it.
proc commands_that_create_the_journal_together_are_all_kept() -> Result[Unit, Error] {
  let owned = owned(extra: {BRIDGE_TEST_COLLIDE: "1"})?
  let home = owned.server.home
  let client = connect(owned)?
  defer { unix.close_fd(client)? }
  for id in ["one", "two"] { unix.write_all_fd(client, bytes.from_text(steer(owned, id, "text")? + "\n"))? }
  creators(owned.server, "effect", 2)?
  let stale = {...owned, target: owned.target.set("run_id", "run_0")}
  unix.write_all_fd(client, bytes.from_text(steer(stale, "stale", "text")? + "\n"))?
  creators(owned.server, "server", 1)?
  fp"{home}/create-effect".write("")?
  for id in ["one", "two"] { wait_for("effects", home / "effects", id)? }
  fp"{home}/create-server".write("")?
  for id in ["one", "two"] { xsh_test.same(id, commanded(owned, "steer", id, "text")?, accepted(id))? }
  xsh_test.same("stale", receipt(owned, ["command", "--command", "stale"])?, rejected("stale-target"))?
  let journal = owner_directory(owned.repository) / owned.id / "commands.jsonl"
  let lines = [json.decode(line)?.require(Map[Any])? for line in journal.read_text()?.split("\n") if line != ""]
  let entries = [f"{line["type"].require(Str)?} {line["command_id"].require(Str)?}" for line in lines]
  xsh_test.same("journal", (entries |> sort()).join(", "), "admitted one, admitted two, result one, result stale, result two")?
  xsh_test.same_int("journal mode", fs.stat(journal)?.mode.bit_and(0o777), 0o600)?
  xsh_test.same_int("other files", [entry for entry in fs.children(journal.parent())?].len(), 1)?
  leave(owned.server)
}

# A call whose line the server cannot read by itself.
proc ask_oddly(server: Server, id: Int, note: Str = "") -> Result[Unit, Error] {
  send(server, "{\"jsonrpc\":\"2.0\",\"id\":" + f"{id}" + r""","method":"tools/call","params":{"name":"quick","arguments":{"note":" """ + note + r""" \ud83d"}}}""")
}

# Four lines are read at once. The cancellation that cannot be read either has ended when call 4 takes its place, and call 5 still waits.
proc calls_still_being_read_are_dropped() -> Result[Unit, Error] {
  let server = serve(faked)?
  let released = fp"{server.home}/repair"
  ask_oddly(server, 6, "hold")?
  counted("the first reading", server, "calls", "repair", 1)?
  cancel(server, 7)?
  let _ = request(server, 9, "ping")?
  released.write("")?
  let _ = works("6", reply(server, 6)?)?
  ask_oddly(server, 7)?
  let _ = works("a cancellation is forgotten when nothing is being read", reply(server, 7)?)?
  released.remove()?

  for id in [1, 2, 3] { ask_oddly(server, id, "hold")? }
  cancel(server, 2, r""", "reason": "cut \ud83d" """)?
  for id in [4, 5] { ask_oddly(server, id, "hold")? }
  counted("readings", server, "calls", "repair", 7)?
  for id in [1, 5] { cancel(server, id)? }
  let _ = request(server, 10, "ping")?
  released.write("")?
  for id in [3, 4] { let _ = works(f"{id}", reply(server, id)?)? }
  leave(server)?
  xsh_test.same_int("calls started", started(server)?, 4)?
  for id in [1, 2, 5] { xsh_test.expect(answered(server, id)? == null, f"the cancelled call {id} got a reply")? }
  xsh_test.same("stderr", text_of(fp"{server.home}/err")?, "")
}

# macOS starts processes with 256 descriptors. Every lane is full, in four repositories, with 95 idle connections besides.
# The server may leave connections waiting, so the rest only connect after the first that gets no answer.
proc a_full_server_fits_into_256_descriptors() -> Result[Unit, Error] {
  let repositories = [new_repository()? for _ in range(4)]
  let server = serve(faked, [word for repository in repositories for word in ["--repo", repository.root.display()]], limit: 256)?
  let places = [Owned(server:, repository:, id: opened(repository, 1)?[0], target: {}) for repository in repositories]
  let job = write_session(places[0].repository, 1, {owner_id: places[0].id, owner_generation: 1})?
  let run_id = json.get(json.decode(owner(faked, places[0].repository, places[0].id, ["jobs"])?.out)?.require(List[Any])?[0], ["run_id"])?
  let target: Map[Any] = {job_id: job, run_id, owner_generation: 1}
  let owned = {...places[0], target}
  let commands = connect(owned)?
  defer { unix.close_fd(commands)? }
  for index in range(16) { unix.write_all_fd(commands, bytes.from_text(steer(owned, f"held-{index}", "wait")? + "\n"))? }
  counted("commands", server, "effects", "held-", 16)?
  var idle: List[Int] = []
  defer { for fd in idle { unix.close_fd(fd)? } }
  var taken = true
  for index in range(95) {
    idle += [connect(places[index % 4])?]
    if taken {
      unix.write_all_fd(idle[index], bytes.from_text("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"hello\"}\n"))?
      taken = unix.poll_fds([{fd: idle[index], events: ["readable"]}], timeout: 2s)? != []
    }
  }
  for id in range(100, 124) { ask(server, id, "tools/call", {name: "slow", arguments: {cwd: repositories[id % 4].lane.display()}})? }
  all_places_taken(server)?
  for id in range(200, 204) { send(server, "{\"jsonrpc\":\"2.0\",\"id\":" + f"{id}" + r""","method":"ping","params":{"note":"hold \ud83d"}}""")? }
  counted("odd lines", server, "calls", "repair", 4)?
  for id in range(300, 308) { ask(server, id, "tools/call", {name: "worker_cancel", arguments: {hold: true}})? }
  for id in [1, 2] { let _ = request(server, id, "ping")? }
  for id in range(300, 308) { xsh_test.same(f"cancellation {id} ended", json.encode(answered(server, id)?)?, "null")? }
  counted("cancellations", server, "calls", "--bridge-dispatch", 32)?
  for name in ["cancel", "repair", "slow", "effect"] { fp"{server.home}/{name}".write("")? }
  for id in range(300, 308) { let _ = works(f"cancellation {id}", reply(server, id)?)? }
  for id in range(100, 124) { let _ = works(f"call {id}", reply(server, id)?)? }
  for id in range(200, 204) { let _ = reply(server, id)? }
  leave(server)?
  xsh_test.same("stderr", text_of(fp"{server.home}/err")?, "")
}

proc a_lost_client_loses_no_receipt() -> Result[Unit, Error] {
  let out = fresh("out")
  fs.mkfifo(out, 0o600)?
  let reader = unix.open_fd(out, nonblock: true)?
  let owned = owned(out)?
  let client = connect(owned)?
  defer { unix.close_fd(client)? }
  unix.write_all_fd(client, bytes.from_text(steer(owned, "last", "wait")? + "\n"))?
  wait_for("effect", fp"{owned.server.home}/effects", "last")?
  unix.close_fd(reader)?
  ask(owned.server, 1, "ping")?
  wait_for("lost reply", fp"{owned.server.home}/err", "a reply was lost")?
  fp"{owned.server.home}/effect".write("")?
  xsh_test.has("receipt", received(client)?, "\"receipt\":\"accepted\"")?
  finished("exit", owned.server)?
  unix.close_fd(owned.server.input)
}

# The client is still there, but reads nothing.
proc a_client_that_stops_reading_holds_up_nobody() -> Result[Unit, Error] {
  let replies = full_pipe()?
  let owned = owned(replies.location)?
  ask(owned.server, 1, "ping")?
  let client = connect(owned)?
  defer { unix.close_fd(client)? }
  fp"{owned.server.home}/effect".write("")?
  unix.write_all_fd(client, bytes.from_text(steer(owned, "last", "wait")? + "\n"))?
  xsh_test.has("receipt", received(client)?, "\"receipt\":\"accepted\"")?
  xsh_test.send_signal(owned.server.child.pid, "TERM")?
  finished("exit", owned.server)?
  unix.close_fd(owned.server.input)?
  unix.close_fd(replies.reader)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "the-server-answers-the-mcp-handshake" => the_server_answers_the_mcp_handshake()
    "bad-lines-do-not-stop-the-server" => bad_lines_do_not_stop_the_server()
    "complaints-that-nobody-reads-do-not-stop-the-server" => complaints_that_nobody_reads_do_not_stop_the_server()
    "a-client-that-stops-reading-holds-up-nobody" => a_client_that_stops_reading_holds_up_nobody()
    "a-bridge-that-is-off-is-inert" => a_bridge_that_is_off_is_inert()
    "native-parents-are-refused" => native_parents_are_refused()
    "the-switch-is-read-at-every-call" => the_switch_is_read_at_every_call()
    "each-call-runs-the-current-source" => each_call_runs_the_current_source()
    "failures-carry-the-reported-message" => failures_carry_the_reported_message()
    "a-slow-call-blocks-nothing" => a_slow_call_blocks_nothing()
    "a-stopped-server-finishes-its-calls" => a_stopped_server_finishes_its_calls()
    "a-call-gets-its-owner" => a_call_gets_its_owner()
    "an-owner-serves-only-its-jobs" => an_owner_serves_only_its_jobs()
    "bad-owner-requests-are-refused" => bad_owner_requests_are_refused()
    "a-command-runs-once" => a_command_runs_once()
    "a-crash-is-uncertain-only-after-admission" => a_crash_is_uncertain_only_after_admission()
    "a-new-server-never-replays" => a_new_server_never_replays()
    "owners-of-one-repository-count-up" => owners_of_one_repository_count_up()
    "the-owner-client-checks-its-flags" => the_owner_client_checks_its_flags()
    "native-sessions-only-observe-and-interrupt" => native_sessions_only_observe_and_interrupt()
    "a-broken-journal-fails-only-its-command" => a_broken_journal_fails_only_its_command()
    "a-held-generation-blocks-only-its-call" => a_held_generation_blocks_only_its_call()
    "a-lost-scratch-directory-is-not-missed" => a_lost_scratch_directory_is_not_missed()
    "every-request-gets-an-answer" => every_request_gets_an_answer()
    "waiting-calls-delay-nothing-else" => waiting_calls_delay_nothing_else()
    "a-lost-client-loses-no-receipt" => a_lost_client_loses_no_receipt()
    "a-burst-for-one-repository-waits-for-places" => a_burst_for_one_repository_waits_for_places()
    "queued-calls-are-dropped" => queued_calls_are_dropped()
    "held-calls-are-dropped" => held_calls_are_dropped()
    "commands-that-create-the-journal-together-are-all-kept" => commands_that_create_the_journal_together_are_all_kept()
    "calls-still-being-read-are-dropped" => calls_still_being_read_are_dropped()
    "a-full-server-fits-into-256-descriptors" => a_full_server_fits_into_256_descriptors()
    "a-killed-server-s-scratch-directories-are-removed" => a_killed_server_s_scratch_directories_are_removed()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

bridge_checkout.install(source, real)?
bridge_checkout.install(source, faked)?
let programs = fp"{faked}/tools/subagent-bridge/src"
(programs / "cli.xsh").write(CALLS)?
(programs / "owner_effect.xsh").write(EFFECTS)?
let repair = (programs / "mcp_repair.xsh").read_text()?
let watched_repair = repair.replace("error RepairError = Invalid\n", with: "error RepairError = Invalid\n" + REPAIRS)
(programs / "mcp_repair.xsh").write(FAKE + watched_repair.replace("io.stdin_bytes()?.decode", with: "given.decode"))?
let creating = "  match staged.hardlink(at: location) {\n"
let record = (programs / "json_record.xsh").read_text()?
xsh_test.has("where a file is created", record, creating)?
(programs / "json_record.xsh").write(record.replace(creating, with: "  collide(location)?\n" + creating) + COLLISION)?
let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
