##! Runs one turn of a Pi worker: pi_host.xsh JOB. Pi can only be used as a library, so a Node process holds the session and
##! `sdk-worker.mjs` in it carries messages. This program decides whether the turn may start, starts it, passes on the parent's steers and
##! writes the result, which `pi_run.xsh` reads.

use api_job
use bridge_access
use fx_supervision as supervision
use json_record as records
use node_program
use pi_access
use pi_profile
use pi_result
use policy_data as data
use process_table
use provider_access as access
use session_record

error HostError = Refused | Lost

type Model = {providerID: Str, id: Str, variant: Str, credentialClass: Str?}
type Job = {
  cwd: Str, model: Model, readOnly: Bool, prompt: Str, sessionDir: Str, resultPath: Str, controlPath: Str, receiptPath: Str,
  priorSessionFile: Str?, priorRunId: Str?,
}
type Admitted = {agent: Str, models: Path?, gateway: Bool, direct: Bool}
type Adapter = {child: ProcessHandle, input: Int, output: Int}
type Native = {id: Str, directory: Str?}

const PROTOCOL = 1
const GATEWAY = "https://ai-gateway.vercel.sh"
const TICK = 100ms
const SECOND = 1000000000
const ANSWER_LIMIT = 300 * SECOND
const STEER_EVERY = 300000000
const LOOK_EVERY = 1500000000
# pi-subagents ends a run at its own deadline, and this much later the host stops waiting for it.
const LAST_LIMIT = data.PI_RUN_DEADLINE_MS * 1000000 + 300 * SECOND
const WOULD_BLOCK = [11, 35]
const SOCKETS = rx"^usr-pi-(\d+)$"

let root = supervision.source_root(module.path() ?? p"pi_host.xsh")

var adapter: Adapter? = null
var partial: List[Bytes] = []
var inbox: List[Map[Any]] = []
var last_id = 0
var session_file: Str? = null
var native: Native? = null
var dispatched = false
var rejected = false
var sockets: Path? = null

pure refused(message: Str) -> Error {
  HostError.Refused(message)
}

proc switches() -> Result[List[data.SwitchState], Error] {
  data.parse_switches((root / "harnesses.json").read_text()?)
}

proc switched_on(job: Job) -> Result[data.PiProvider, Error] {
  bridge_access.require_enabled(root)?
  let provider = pi_profile.provider_of(job.model.providerID)
  return Err(refused("Unapproved Pi provider")) when provider == null
  if data.pi_provider_enabled(provider, switches()?) { Ok(provider) } else { Err(refused(f"Pi provider {provider} is disabled in harnesses.json")) }
}

# Everything that must hold before a paid turn starts, checked again here because time has passed since the bridge chose this route.
proc admitted(job: Job, scratch: Path) -> Result[Admitted, Error] {
  let provider = switched_on(job)?
  let tier = pi_profile.tier_of(provider, job.model.id, job.model.variant, job.readOnly)
  return Err(refused("Unapproved Pi tier, model/effort or tool scope")) when tier == null
  if access.contributor_model(job.model.id) and !access.contributor_allowed(fp"{job.cwd}") {
    return Err(refused("Contributor-model data-use policy forbids this worker; choose a non-contributor route"))
  }
  let direct = provider == .DirectApiProvider
  let expected = if direct { session_record.DIRECT_CREDENTIAL } else { null }
  return Err(refused("Pi credential class does not match its route")) when job.model.credentialClass != expected
  let directory = if direct { scratch / "agent" } else { pi_profile.agent_directory() }
  if direct { pi_profile.write_direct_api(directory, tier, switches()?)? }
  let gateway = provider == .GatewayProvider
  if gateway {
    guard let key = access.token_pass_key() else { return Err(refused(access.TOKEN_PASS_MISSING_KEY)) }
    pi_access.require_native(directory, provider, key)?
  }
  if !direct and (job.priorRunId == null or gateway) { pi_profile.check(directory, switches()?, provider)? }
  var models: Path? = null
  if provider == .OpenRouterProvider {
    let _ = access.openrouter_preflight(access.openrouter_key())?
    models = pi_access.write_openrouter_models(directory, fp"{job.sessionDir}")?
  }
  Ok(Admitted(agent: pi_profile.agent_name(provider, tier), models:, gateway:, direct:))
}

proc keep(chunk: Bytes) -> Result[Unit, Error] {
  partial += [chunk]
  return Ok() when regex.find_bytes("\\n", chunk)?.is_empty()
  let held = bytes.concat(partial)
  let last = regex.find_bytes("\\n", held)?[-1]
  partial = [held[last.end..]]
  for line in held[..last.start].utf8()?.split("\n") { inbox += [json.decode(line)?.require(Map[Any])?] }
  Ok()
}

# The run's session is on disk, so the adapter only has to notice that its input ended.
proc disconnect() {
  guard let held = adapter else { return }
  adapter = null
  supervision.close_fd(held.input)
  let ended = process.wait_timeout([held.child], 5s) ?? null
  if ended == null { let _ = held.child.cancel() }
  supervision.close_fd(held.output)
}

# Moves what the adapter has said into the inbox, waiting this long for something.
proc take(patience: Duration) -> Result[Unit, Error] {
  guard let held = adapter else { return Err(HostError.Lost("the Pi SDK process is not running")) }
  let ended = process.wait_timeout([held.child], 0ms)? != null
  let _ = unix.poll_fds([{fd: held.output, events: ["readable"]}], timeout: if ended { 0ms } else { patience })?
  var closed = ended
  loop {
    let chunk = supervision.read_chunk(held.output)
    break when chunk == null
    if chunk.is_empty() {
      closed = true
      break
    }
    keep(chunk)?
  }
  if closed { disconnect() }
  Ok()
}

# The adapter may itself be waiting to be read, so a full pipe is not waited for without reading.
proc tell(message: Map[Any]) -> Result[Unit, Error] {
  var rest = bytes.from_text(json.encode(message)? + "\n")
  while !rest.is_empty() {
    guard let held = adapter else { return Err(HostError.Lost("the Pi SDK process is not running")) }
    match unix.write_fd(held.input, rest) {
      Ok(count) => { rest = rest.slice(count) }
      Err(failure) => {
        return Err(failure) when (failure.errno ?? 0) not in WOULD_BLOCK
        take(TICK)?
      }
    }
  }
  Ok()
}

proc ask(method: Str, params: Map[Any]) -> Result[Int, Error] {
  last_id += 1
  tell({id: last_id, method, params})?
  Ok(last_id)
}

pure failure_in(message: Map[Any]) -> Str {
  records.text(message, "message") ?? "unknown error"
}

# Waits for one message; other ones stay in the inbox.
proc awaited(kind: Str, id: Int?) -> Result[Map[Any], Error] {
  let limit = time.monotonic()? + ANSWER_LIMIT
  while time.monotonic()? < limit {
    for message in inbox {
      return Err(refused(failure_in(message))) when records.field(message, "type") == "error"
      if records.field(message, "type") == kind and records.integer(message, "id") == id {
        inbox = [other for other in inbox if other != message]
        return Ok(message)
      }
    }
    return Err(HostError.Lost("the Pi SDK process ended before the run did")) when adapter == null
    take(TICK)?
  }
  Err(HostError.Lost("the Pi SDK process did not answer within 5 minutes"))
}

pure data_of(message: Map[Any]) -> Result[Map[Any], Error] {
  let reply = records.object(records.field(message, "reply")) ?? {}
  return Err(refused(failure_in(records.object(records.field(reply, "error")) ?? {}))) when records.field(reply, "success") != true
  let answer = records.object(records.field(reply, "data"))
  if answer == null { Err(refused("no data")) } else { Ok(answer) }
}

proc answered(method: Str, params: Map[Any]) -> Result[Map[Any], Error] {
  match data_of(awaited("reply", ask(method, params)?)?) {
    Ok(answer) => Ok(answer)
    Err(failure) => Err(refused(f"pi-subagents RPC rejected {method}: {failure.message}"))
  }
}

# The adapter's socket for a direct API run. Its path must fit in the 104 bytes macOS allows, and a killed host leaves its directory behind.
proc socket_directory() -> Result[Path, Error] {
  let base = fp"{env.get("HOME")?}/.s"
  base.mkdir()?
  for entry in fs.children(base)? {
    continue when !SOCKETS.matches(entry.name)
    if !process_table.exists(SOCKETS.captures(entry.name)[1].parse_int() ?? 0) { let _ = entry.path.remove() }
  }
  let name = f"usr-pi-{process.current_pid()?}"
  with held = fs.open_root(base)? { held.mkdir(fp"{name}".require()?, mode: 0o700) }?
  sockets = base / name
  Ok(base / name)
}

proc connect(job: Job, allowed: Admitted, directory: Path) -> Result[Unit, Error] {
  var variables = if allowed.direct { node_program.isolated(directory)? } else { node_program.environment()? }
  variables["USR_BRIDGE_PI_AGENT"] = bytes.from_text(allowed.agent)
  let input = supervision.open_fifo(directory, "in")?
  let output = supervision.open_fifo(directory, "out")?
  let argv = node_program.argv()
  var directApi: Any = null
  var credential: Int? = null
  if allowed.direct {
    guard let key = access.direct_key() else { return Err(refused("vault CODEX_API_KEY unavailable or locked")) }
    let private = socket_directory()?
    let fd = api_job.key_descriptor(key)?
    credential = fd
    variables["PI_CODEX_API_KEY_FD"] = bytes.from_text(f"{fd}")
    variables["PI_SUBAGENTS_TEMP_ROOT"] = bytes.from_text(f"{job.sessionDir}/direct-runs")
    directApi = {agentDir: f"{directory}/agent", socketDir: private.display(), wireEffort: job.model.variant, limits: data.DIRECT_API_LIMITS}
  }
  let plan = process.command_argv(argv[0], argv, cwd: fp"{job.cwd}", env: variables, env_clear: true, stdin: input.location, stdout: output.location)
  let child = spawn plan
  if credential != null { api_job.close_fd(credential) }
  supervision.close_fd(input.reader)
  supervision.close_fd(output.holder)
  adapter = Adapter(child: child?, input: input.holder, output: output.reader)
  let extensions = root / "dotfiles/base/.pi/agent/extensions"
  let auth: Any = if allowed.gateway { {origin: GATEWAY, variable: "VERCEL_TOKEN_PASS_API_KEY"} } else { null }
  tell({
    version: PROTOCOL, cwd: job.cwd, sessionDir: job.sessionDir, priorSessionFile: job.priorSessionFile, provider: job.model.providerID,
    model: job.model.id, thinking: job.model.variant, modelsPath: allowed.models?.display(), auth, directApi,
    childExtensions: [
      {id: "usr-nested-tier-guard-v1", path: f"{root}/tools/subagent-bridge/src/child-guard.mjs"},
      {id: "usr-shell-rule-v1", path: f"{extensions}/shell-rule.js"},
      {id: "usr-git-execution-guard-v1", path: f"{extensions}/git-execution-guard.js"},
    ],
  })?
  session_file = records.text(awaited("ready", null)?, "sessionFile")
  let version = records.field(answered("ping", {})?, "version")
  if version == 1 { Ok() } else { Err(refused("Unsupported pi-subagents RPC version")) }
}

proc dispatch(job: Job, allowed: Admitted) -> Result[Native, Error] {
  let prior = job.priorRunId
  let params: Map[Any] = if prior == null {
    {
      agent: allowed.agent, task: job.prompt, async: true, cwd: job.cwd, worktree: false,
      model: f"{job.model.providerID}/{job.model.id}:{job.model.variant}", options: {agentScope: "user"}, timeoutMs: data.PI_RUN_DEADLINE_MS,
    }
  } else { {id: prior, message: job.prompt, timeoutMs: data.PI_RUN_DEADLINE_MS} }
  let _ = switched_on(job)?
  dispatched = true
  let details = records.object(records.field(answered(if prior == null { "spawn" } else { "resume" }, params)?, "details")) ?? {}
  let id = records.text(details, "asyncId") ?? records.text(details, "runId") ?? ""
  return Err(refused("pi-subagents RPC returned no trustworthy async run identity")) when !pi_result.safe_id(id)
  let directory = records.text(details, "asyncDir") ?? ""
  let started = Native(id:, directory: if directory == "" { null } else { directory })
  native = started
  let admission = job.resultPath.replace(".result.json", with: ".admission.json")
  supervision.write_receipt(admission, json.encode({runId: id, asyncDir: started.directory, admitted_at: records.iso(time.now())?})?)?
  Ok(started)
}

proc left_behind(job: Job, ran: Native) -> pi_result.Outcome? {
  pi_result.of_artifacts(fp"{job.sessionDir}", ran.directory, ran.id)
}

pure names(event: Map[Any], id: Str) -> Bool {
  let places = [event, records.object(records.field(event, "details")) ?? {}]
  places |> any { |place| ["runId", "id", "asyncId"] |> any { |name| records.field(place, name) == id } }
}

# The files of a run count its whole usage, its completion event may not.
proc completed(job: Job, ran: Native, event: Map[Any]) -> pi_result.Outcome {
  let outcome = pi_result.of_event(event)
  let files = left_behind(job, ran)
  if files == null or files.usage == null { outcome } else { {...outcome, usage: files.usage} }
}

proc steer_receipt(job: Job, request: Str, message: Map[Any]) -> Result[Unit, Error] {
  let receipt: Map[Any] = match data_of(message) {
    Ok(answer) => {id: request, ok: true, data: answer}
    Err(failure) => {id: request, ok: false, error: failure.message}
  }
  records.append(fp"{job.receiptPath}", receipt)
}

# The parent's steers after the first TAKEN lines. An unfinished line is left for later.
proc steers_after(job: Job, taken: Int) -> Result[List[Str], Error] {
  let written = (records.read_file(fp"{job.controlPath}") ?? "").split("\n")[..-1]
  if written.len() <= taken or !data.on(switches()?, .SubagentBridge) { Ok([]) } else { Ok(written[taken..]) }
}

proc watch(job: Job, ran: Native) -> Result[pi_result.Outcome, Error] {
  let limit = time.monotonic()? + LAST_LIMIT
  var steering: Map[Str] = {}
  var taken = 0
  var status = 0
  var by_id = true
  var next_steer = 0
  var next_look = time.monotonic()? + LOOK_EVERY
  while time.monotonic()? < limit {
    let messages = inbox
    inbox = []
    for message in messages {
      let id = records.integer(message, "id") ?? 0
      match records.text(message, "type") ?? "" {
        "directApiRejected" => { rejected = (records.integer(message, "status") ?? 0) in [401, 403, 429] }
        "complete" => {
          let event = records.object(records.field(message, "event")) ?? {}
          return Ok(completed(job, ran, event)) when names(event, ran.id)
        }
        "error" => { return Err(refused(failure_in(message))) }
        "reply" => {
          if f"{id}" in steering { steer_receipt(job, steering[f"{id}"], message)? }
          if id == status {
            status = 0
            match data_of(message) {
              Ok(answer) => { if let outcome = pi_result.of_status(answer) { return Ok(outcome) } }
              Err(_) => ()
            }
          }
        }
        else => ()
      }
    }
    return Err(HostError.Lost("the Pi SDK process ended before the run did")) when adapter == null
    let now = time.monotonic()?
    if now >= next_steer {
      next_steer = now + STEER_EVERY
      for line in steers_after(job, taken)? {
        taken += 1
        let steer = records.object(json.decode(line) ?? null) ?? {}
        let request = records.text(steer, "id") ?? ""
        let note = records.text(steer, "message") ?? ""
        if request != "" and note != "" { steering[f"{ask("steer", {id: ran.id, message: note})?}"] = request }
      }
    }
    if now >= next_look {
      next_look = now + LOOK_EVERY
      if let outcome = left_behind(job, ran) { return Ok(outcome) }
      if status == 0 {
        status = ask("status", if by_id { {id: ran.id} } else { {runId: ran.id} })?
        by_id = !by_id
      }
    }
    take(TICK)?
  }
  let last = left_behind(job, ran)
  if last == null { Err(HostError.Lost("Timed out waiting for native subagent completion")) } else { Ok(last) }
}

proc turn(job: Job, directory: Path) -> Result[pi_result.Outcome, Error] {
  let allowed = admitted(job, directory)?
  connect(job, allowed, directory)?
  watch(job, dispatch(job, allowed)?)
}

proc main_turn(location: Path) -> Result[Bool, Error] {
  let job = records.read(location)?.require(Job)?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let ended = turn(job, scratch.host_path()?)
  disconnect()
  if sockets != null { let _ = sockets.remove() }
  let outcome = match ended {
    Ok(found) => found
    Err(failure) => {
      let recovered = if native == null { null } else { left_behind(job, native) }
      let state: pi_result.Ending = if dispatched { .Unknown } else { .Failed }
      recovered ?? pi_result.Outcome(state:, error: failure.message, text: null, usage: null)
    }
  }
  let run_id = native?.id
  let kept = if session_file == null { job.priorSessionFile } else { session_file }
  let noted = pi_result.with_notes(fp"{job.sessionDir}", run_id ?? "", outcome)
  supervision.write_receipt(job.resultPath, json.encode({
    state: f"{noted.state}", error: noted.error, text: noted.text, usage: noted.usage, runId: run_id, sessionFile: kept,
    dispatched, firstRequestRejected: rejected,
  })?)?
  Ok(ended is Ok(_))
}

match main_turn(fp"{args[0]}") {
  Ok(true) => ()
  Ok(false) => exit 1
  Err(failure) => {
    io.write_stderr(f"pi_host: {failure.message}\n")?
    exit 1
  }
}
