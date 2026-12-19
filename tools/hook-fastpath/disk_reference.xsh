##! The disk reference with controlled counters, for the replay fixture only (see disk-reference).
##!
##! It is agent-disk-pressure with the disk reading fixed to the available bytes in HOOK_FASTPATH_AVAILABLE,
##! rounded down to whole 4096 byte blocks of a 2 TiB volume.

use agent_disk_pressure

const BLOCK = 4096
const TOTAL = 2199023255552

proc reading() -> Result[agent_disk_pressure.Source, Error] {
  let available = env.get("HOOK_FASTPATH_AVAILABLE")?.parse_int()?
  Ok(agent_disk_pressure.Fixed(agent_disk_pressure.Sample(path: "/", available: available / BLOCK * BLOCK, total: TOTAL)))
}

proc dispatch(argv: List[Str]) -> Result[Int, Error] {
  let source = reading()?
  match argv {
    ["hook"] => agent_disk_pressure.run_hook(source)
    ["notify"] => agent_disk_pressure.run_notify(source)
    ["status"] => agent_disk_pressure.run_status(source)
    else => {
      eprint "usage: disk-reference hook|notify|status"
      Ok(2)
    }
  }
}

match dispatch(args) {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"disk-reference: {failure.message}"
    exit 2
  }
}
