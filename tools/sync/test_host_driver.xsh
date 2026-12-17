##! Drive sync_host from test_xsh_host.xsh: run one host or kache task action and print its probe or failure.

use sync_host

let progress_stderr = args.len() > 5
let context = sync_host.Context(root: Path(args[0]), home: env.path("HOME")?, ownership: Path(args[1]), platform: args[2], progress_stderr: progress_stderr)
let task = args[3]
let action = args[4]
if action == "status" {
  let found = if task == "kache" { sync_host.kache_status(context) } else if task == "alpine" { sync_host.alpine_status(context) } else { sync_host.mac_packages_status(context) }
  match found {
    Ok(probe) => print f"{probe.current} {probe.detail}"
    Err(failure) => print f"error: {failure.message}"
  }
} else {
  let done = if task == "kache" { sync_host.kache_apply(context) } else if task == "alpine" { sync_host.alpine_apply(context) } else { sync_host.mac_packages_apply(context) }
  match done {
    Ok(_) => print "ok"
    Err(failure) => print f"error: {failure.message}"
  }
}
