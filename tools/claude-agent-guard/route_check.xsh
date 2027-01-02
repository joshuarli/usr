##! Reads the guarded tiers' route availability from the bridge's read-only model check.
##!
##! The bridge's model_check reads route exhaustion under the repository's .work/worker-bridge state and its
##! provider probes, so this file is the adapter's remaining coupling to the bridge.

use json_record as records
use policy_data as data
use worker_start

error CheckError = Usage

const GUARDED_MODEL = "sonnet"
const CHECK = "--check"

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

proc run_check() -> Result[Unit, Error] {
  if args.len() == 2 and args[0] == CHECK { return io.write_stdout(f"{all_have_routes(args[1])?}\n") }
  Err(CheckError.Usage("usage: claude-agent-guard --check CWD"))
}

match run_check() {
  Ok(_) => exit 0
  Err(failure) => {
    io.write_stderr(f"claude-agent-guard: Error: {failure.message}\n")?
    exit 1
  }
}
