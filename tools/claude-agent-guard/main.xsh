##! Claude Code PreToolUse hook for the Agent tool: deny a native sonnet subagent while the bridge has a route for its tiers.
##!
##! Finding out what each provider can serve takes seconds and can stall, so a process of its own does it under a deadline.

use delegation
use policy_data as data

error GuardError = Usage | Unchecked

const GUARDED_MODEL = "sonnet"
const CHECK = "--check"
const CHECK_LIMIT = 10s
const REMEDY = "in a session started with USR_DELEGATION=native. If the owner asked for native subagents here, report this block instead of changing the model."

let here = (module.path() ?? p"main.xsh").parent()
let root = here.parent().parent()

pure guarded_tiers() -> List[Str] {
  let models = data.pins().nativeFallback.claudeModels
  [tier for tier in ["mechanic", "worker"] if models[tier] == GUARDED_MODEL]
}

pure object_of(value: Any) -> Map[Any]? {
  value.require(Map[Any]) ?? null
}

pure field_of(record: Map[Any], name: Str) -> Any {
  record.get(name) ?? null
}

pure text_of(record: Map[Any], name: Str) -> Str? {
  field_of(record, name).require(Str) ?? null
}

proc check_argv(cwd: Str) -> Result[List[Str], Error] {
  let host = system.uname()?
  let machine = if host.machine == "arm64" { "aarch64" } else { host.machine }
  let triple = if host.sysname == "Darwin" { f"{machine}-apple-darwin" } else { f"{machine}-unknown-linux-musl" }
  let bootstrap = path.absolute(here / "../../bootstrap")?
  let program = path.absolute(here / "route_check.xsh")?
  Ok(["/bin/sh", (bootstrap / "xsh-run").display(), triple, (bootstrap / "xsh-runtime.lock").display(),
      program.display(), "--", CHECK, cwd])
}

proc denial(cwd: Str) -> Result[Str?, Error] {
  let argv = check_argv(cwd)?
  let ran = match process.capture(process.command_argv(argv[0], argv, stdin: b"", timeout: CHECK_LIMIT)) {
    Ok(found) => found
    Err(ProcessError.Timeout {..}) => {
      return Ok(f"The check for an available subagent-bridge route did not finish, so native {GUARDED_MODEL} stays blocked. Run worker_model_check to see what stalls and try again, or work {REMEDY}")
    }
    Err(failure) => { return Err(failure) }
  }
  return Err(GuardError.Unchecked(ran.stderr.decode_lossy().trim())) when !ran.status.ok
  return Ok(null) when ran.stdout.decode_lossy().trim() != "true"
  Ok(f"Native {GUARDED_MODEL} subagents are the fallback for {guarded_tiers().join(" and ")} lanes, and subagent-bridge has an available route. Start the lane with worker_start instead. Native {GUARDED_MODEL} is allowed once worker_model_check shows no available route, or work {REMEDY}")
}

proc forward_check(cwd: Str) -> Result[Unit, Error] {
  let argv = check_argv(cwd)?
  let ran = match process.capture(process.command_argv(argv[0], argv, stdin: b"")) {
    Ok(found) => found
    Err(failure) => { return Err(failure) }
  }
  io.write_stdout_bytes(ran.stdout)?
  io.write_stderr_bytes(ran.stderr)?
  if !ran.status.ok {
    exit 1 unless ran.status.exited()
    exit ran.status.exit_code()?
  }
  Ok()
}

proc guard_call() -> Result[Unit, Error] {
  delegation.require_parent()?
  let event = json.decode(io.stdin_bytes()?.decode_lossy())?.require(Map[Any]) ?? { |_| return Ok() }
  let model = text_of(object_of(field_of(event, "tool_input")) ?? {}, "model") ?? ""
  guard let cwd = text_of(event, "cwd") else { return Ok() }
  return Ok() when field_of(event, "tool_name") != "Agent" or GUARDED_MODEL not in model or !delegation.delegation_enabled(root)
  if let reason = denial(cwd)? {
    io.write_stdout(json.encode({hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: reason}})? + "\n")?
  }
  Ok()
}

proc run_hook() -> Result[Unit, Error] {
  if args.len() == 2 and args[0] == CHECK { return forward_check(args[1]) }
  return Err(GuardError.Usage("usage: claude-agent-guard")) when args != []
  guard_call()
}

match run_hook() {
  Ok(_) => exit 0
  Err(failure) => {
    io.write_stderr(f"claude-agent-guard: Error: {failure.message}\n")?
    exit 1
  }
}
