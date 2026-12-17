##! Verify or repair installed locked tool cache entries through buildlib's manifest checker.
##! Usage: sync_tool_check.xsh -- verify|repair LOCK CACHE TRIPLE TOOL...

use sync_fetch
use tool_install

error ToolCheckError = Usage

enum ToolCheckAction { Verify, Repair }

proc fetch(url: Str, size: Int, dest: Path) -> Result[Unit, Error] {
  sync_fetch.download(url, size + 1, dest)
}

proc usage(problem: Str) -> Result[Unit, Error] {
  Err(ToolCheckError.Usage(f"usage: sync_tool_check.xsh -- verify|repair LOCK CACHE TRIPLE TOOL...: {problem}"))
}

proc action_of(token: Str) -> Result[ToolCheckAction, Error] {
  match token {
    "verify" => Ok(.Verify)
    "repair" => Ok(.Repair)
    else => Err(ToolCheckError.Usage(f"unknown action: {token}"))
  }
}

proc parse() -> Result[Unit, Error] {
  return usage("expected verify or repair, LOCK, CACHE, TRIPLE and TOOL...") when args.len() < 5
  let action = action_of(args[0])?
  let options = tool_install.InstallOptions(lock: Path(args[1]), cache: Path(args[2]), target: args[3], tools: args[4..])
  let healthy = tool_install.check_selected(options, fetch, action == .Repair)?
  if !healthy { exit 1 }
  Ok(())
}

match parse() {
  Ok(_) => { exit 0 }
  Err(failure) => {
    eprint f"sync_tool_check: {failure.message}"
    exit if failure is ToolCheckError.Usage { 2 } else { 1 }
  }
}
