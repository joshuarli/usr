##! Drive sync_pi_tasks from test_xsh_pi_tasks.py: run one pi task action and print its probe or failure.

use sync_pi_tasks

let home = env.path("HOME")?
let root = Path(args[0])
let task = args[1]
let action = args[2]
if action == "status" {
  let found = if task == "auth" { sync_pi_tasks.auth_status(home) } else { sync_pi_tasks.extensions_status(root) }
  match found {
    Ok(probe) => print f"{probe.current} {probe.conflict} {probe.detail}"
    Err(failure) => print f"error: {failure.message}"
  }
} else {
  let done = if task == "auth" { sync_pi_tasks.auth_apply(home) } else { sync_pi_tasks.extensions_apply(root) }
  match done {
    Ok(_) => print "ok"
    Err(failure) => print f"error: {failure.message}"
  }
}
