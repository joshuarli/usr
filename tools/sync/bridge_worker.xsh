##! Run the Claude bridge worker action on the checkout in BRIDGE_ROOT, or the working directory when it is unset: bridge_worker.xsh claude plan|check|install|remove.

use sync_bridges
use sync_links
use sync_worker_cli

proc environment() -> Result[sync_bridges.WorkerEnv, Error] {
  let named = env.get_or("BRIDGE_ROOT", "")?
  let root = (if named == "" { p"." } else { Path(named) }).resolve()?
  let switches = sync_links.read_switches(root)?
  Ok(sync_bridges.WorkerEnv(root: root.display(), home: env.get_or("HOME", "")?, state_home: env.get_or("XDG_STATE_HOME", "")?,
                            path: env.get_or("PATH", "/bin:/usr/bin")?, enabled: switches.get("subagent-bridge")?))
}

if args.len() < 1 or args[0] != "claude" {
  eprint "usage: bridge_worker.xsh claude {plan|check|install|remove}"
  exit 2
}
exit sync_worker_cli.perform(environment, args[1..], "bridge_worker.xsh claude")
