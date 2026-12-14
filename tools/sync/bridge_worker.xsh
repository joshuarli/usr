##! Run a bridge worker action on the checkout in BRIDGE_ROOT, or the working directory when it is unset: bridge_worker.xsh claude|pi plan|check|install|remove [--core].

use sync_bridges
use sync_links
use sync_worker_cli

proc environment() -> Result[sync_bridges.WorkerEnv, Error] {
  let named = env.get_or("BRIDGE_ROOT", "")?
  let root = (if named == "" { p"." } else { Path(named) }).resolve()?
  let switches = sync_links.read_switches(root)?
  Ok(sync_bridges.WorkerEnv(root: root.display(), home: env.get_or("HOME", "")?, state_home: env.get_or("XDG_STATE_HOME", "")?,
                            data_home: env.get_or("XDG_DATA_HOME", "")?, path: env.get_or("PATH", "/bin:/usr/bin")?,
                            enabled: switches.get("pi-subagent-bridge")?))
}

if args.len() < 1 or args[0] not in ["claude", "pi"] {
  eprint "usage: bridge_worker.xsh claude|pi {plan|check|install|remove} [--core]"
  exit 2
}
exit sync_worker_cli.perform(environment, args[0], args[1..], f"bridge_worker.xsh {args[0]}")
