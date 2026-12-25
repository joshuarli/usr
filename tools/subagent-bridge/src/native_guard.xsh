##! A Claude Code hook that denies a native subagent of the fallback model while the bridge has a route for its tiers.
##!
##! Finding out what each provider can serve takes seconds and can stall, so a process of its own does it under a deadline.

use bridge_access
use json_record as records
use policy_data as data
use worker_start
use xsh_program

error GuardError = Usage | Unchecked

const GUARDED_MODEL = "sonnet"
const CHECK = "--check"
const CHECK_LIMIT = 10s
const REMEDY = "in a session started with USR_DELEGATION=native. If the owner asked for native subagents here, report this block instead of changing the model."

let root = (module.path() ?? p"native_guard.xsh").parent().parent().parent().parent()

pure guarded_tiers() -> List[Str] {
  let models = data.pins().nativeFallback.claudeModels
  [tier for tier in ["mechanic", "worker"] if models[tier] == GUARDED_MODEL]
}

proc has_route(cwd: Str, tier: Str) -> Result[Bool, Error] {
  for {value: lane} in worker_start.model_check(cwd, tier)? {
    return Ok(true) when records.field(records.object(lane) ?? {}, "available") == true
  }
  Ok(false)
}

proc all_have_routes(cwd: Str) -> Result[Bool, Error] {
  for tier in guarded_tiers() { return Ok(false) when !has_route(cwd, tier)? }
  Ok(guarded_tiers() != [])
}

proc denial(cwd: Str) -> Result[Str?, Error] {
  let argv = xsh_program.argv("native_guard.xsh", given: [CHECK, cwd])?
  let ran = match process.capture(process.command_argv(argv[0], argv, stdin: b"", timeout: CHECK_LIMIT)) {
    Ok(found) => found
    Err(ProcessError.Timeout {..}) => {
      return Ok(f"The check for an available subagent-bridge route did not finish, so native {GUARDED_MODEL} stays blocked. Run worker_model_check to see what stalls and try again, or work {REMEDY}")
    }
    Err(failure) => { return Err(failure) }
  }
  return Err(GuardError.Unchecked(ran.stderr.decode_lossy().trim())) when !ran.status.ok
  return Ok(null) when ran.stdout.decode_lossy().trim() != "true"
  Ok(f"Native {GUARDED_MODEL} subagents are the fallback for {guarded_tiers().join(" and ")} lanes, and subagent-bridge has an available route. Start the lane with worker_start instead. Native {GUARDED_MODEL} is allowed once worker_model_check shows no available route, or {REMEDY}")
}

proc guard_call() -> Result[Unit, Error] {
  bridge_access.require_parent()?
  let event = json.decode(io.stdin_bytes()?.decode_lossy())?.require(Map[Any]) ?? { |_| return Ok() }
  let model = records.text(records.object(records.field(event, "tool_input")) ?? {}, "model") ?? ""
  guard let cwd = records.text(event, "cwd") else { return Ok() }
  return Ok() when records.field(event, "tool_name") != "Agent" or GUARDED_MODEL not in model or !bridge_access.delegation_enabled(root)
  if let reason = denial(cwd)? {
    io.write_stdout(json.encode({hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: reason}})? + "\n")?
  }
  Ok()
}

proc run_hook() -> Result[Unit, Error] {
  if args.len() == 2 and args[0] == CHECK { return io.write_stdout(f"{all_have_routes(args[1])?}\n") }
  return Err(GuardError.Usage("usage: subagent-bridge claude-agent-guard")) when args != []
  guard_call()
}

match run_hook() {
  Ok(_) => exit 0
  Err(failure) => {
    io.write_stderr(f"subagent-bridge: Error: {failure.message}\n")?
    exit 1
  }
}
