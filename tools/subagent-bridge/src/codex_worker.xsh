##! Starts and stops the bridge's Codex workers. `codex_run.xsh` reads how one stands.

use bridge_access
use host_admission as admission
use json_record as records
use policy_data as data
use process_table
use provider_access as access
use xsh_program

## Codex may not run this work.
export error CodexError = Refused

## Where a run that the session already recorded writes.
export type Planned = {output: Str, errors: Str, started_at: Str}
## One Codex turn. RESUME names the thread to continue. A read-only worker is a scout, which owns no paths and gets no shell.
export type Request = {directory: Path, logs: Path, prompt: Str, model: Str, effort: Str, read_only: Bool, resume: Str?, planned: Planned?}

const API_KEYS = ["OPENAI_API_KEY", "CODEX_API_KEY"]

# Records how Codex ended, because the bridge call that starts a worker does not outlive it. The shell stays the run's process, so a signal
# to the run's group ends it before it can record anything. It cannot tell a signal from a status above 128, so it records what it saw.
# `process_table.xsh` looks for the first line.
const RECORD_EXIT = r"""# subagent-bridge exit recorder
record=$1; shift
"$@"
status=$?
umask 077
printf '{"pid":%s,"code":%s,"signal":null}' "$$" "$status" > "$record.tmp" && mv -f "$record.tmp" "$record"
exit "$status"
"""

# A session that recorded where its run will write finds the worker by this PID when the bridge ends before it can record one.
const RECORD_PID = r"""printf "%s\n" "$$" > "$1" || exit 1; shift; exec "$@"
"""

let source = module.path() ?? p"codex_worker.xsh"

proc require_codex(root: Path) -> Result[Unit, Error] {
  bridge_access.require_enabled(root)?
  let switches = data.parse_switches((root / "harnesses.json").read_text()?)?
  return Err(CodexError.Refused("Codex is disabled in harnesses.json")) when !data.on(switches, .Codex)
  return Err(CodexError.Refused("Codex bridge worker is disabled in harnesses.json")) when !data.on(switches, .CodexBridgeWorker)
  Ok()
}

# A writer loads the user's Codex config for its goals, memories and instructions; the later flags still pin the model, effort, sandbox and
# approval, and keep the worker a leaf. A scout ignores it: its guarantee rests on having no tools, and that config can add MCP servers.
proc arguments(request: Request) -> Result[List[Str], Error] {
  let config = if request.read_only { ["--ignore-user-config"] } else { ["--enable", "goals", "-c", "agents.enabled=false"] }
  let limits = if request.read_only {
    let server = xsh_program.argv("codex_scout.xsh")?
    ["--disable", "shell_tool", "--disable", "unified_exec", "--disable", "computer_use", "--disable", "browser_use", "--disable", "in_app_browser",
     "-c", f"mcp_servers.bridge_scout.command={json.encode(server[0])?}", "-c", f"mcp_servers.bridge_scout.args={json.encode(server[1..])?}"]
  } else { [] }
  let turn = if let thread = request.resume { ["resume", thread, request.prompt] } else { [request.prompt] }
  Ok(["exec", "--json", @config, "--disable", "multi_agent", "-c", "model_provider=\"openai\"", "-c", f"model_reasoning_effort=\"{request.effort}\"",
      "-c", "approval_policy=\"never\"", "--sandbox", "danger-full-access", "--model", request.model, @limits, @turn])
}

## Starts a Codex turn in the background and returns its record. Codex signs in with ChatGPT, so it never sees an API key.
export proc start(request: Request) -> Result[process_table.Run, Error] {
  require_codex(path.absolute(source.parent() / "../../..")?)?
  return Err(CodexError.Refused(f"Prohibited Codex model: {request.model}")) when data.banned(request.model, data.BANNED_MODELS)
  let stem = (request.logs / records.uuid()?).display()
  let planned = request.planned ?? Planned(output: f"{stem}.codex.ndjson", errors: f"{stem}.codex.stderr", started_at: records.iso(time.now())?)
  let recorded = ["/bin/sh", "-c", RECORD_EXIT, "bridge-codex", f"{planned.output}.exit.json", "codex", @arguments(request)?]
  let argv = if request.planned == null { recorded } else { ["/bin/sh", "-c", RECORD_PID, "bridge-launch", f"{planned.output}.pid", @recorded] }
  let environment = {name: value for {key: name, value} in access.worker_environment()? if name not in API_KEYS}
  let output = fp"{planned.output}"
  let worker = admission.worker(argv, admission.leaf_of("codex", output), environment)?
  let pid = admission.start(worker, request.directory, output, fp"{planned.errors}", hint: f"See {planned.errors}.")?
  Ok(process_table.Run(pid:, output: planned.output, errors: planned.errors, started_at: planned.started_at, proc_start: process_table.start_time(pid)))
}

## Asks a Codex run that works in DIRECTORY to end; false when its process cannot be proven to be that run.
export proc cancel(ran: process_table.Run, directory: Path) -> Bool {
  process_table.terminate(ran, directory, "codex")
}
