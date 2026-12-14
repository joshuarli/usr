##! Run one sync_bridges action for test_xsh_bridges.xsh as the matching Python helper's command line would, reading its environment and the switchboard under BRIDGE_ROOT.

use sync_bridges
use sync_links

proc opencode(action: Str) -> Result[Unit, Error] {
  let setting = sync_bridges.OpencodeEnv(root: env.get_or("BRIDGE_ROOT", "")?, home: env.get_or("HOME", "")?,
                                         config_home: env.get_or("XDG_CONFIG_HOME", "")?, state_home: env.get_or("XDG_STATE_HOME", "")?,
                                         session: env.get_or("OPENCODE", "")? != "", path: env.get_or("PATH", "/bin:/usr/bin")?)
  if action == "remove" {
    sync_bridges.opencode_remove(setting)
  } else {
    sync_bridges.opencode_verify_absent(setting)
  }
}

proc mail(action: Str) -> Result[Unit, Error] {
  let switches = sync_links.read_switches(Path(env.get_or("BRIDGE_ROOT", "")?))?
  let setting = sync_bridges.MailEnv(home: env.get_or("HOME", "")?, data_home: env.get_or("XDG_DATA_HOME", "")?,
                                     config_home: env.get_or("XDG_CONFIG_HOME", "")?, claude: switches.get("claude")?, pi: switches.get("pi")?)
  if action == "install" {
    sync_bridges.mail_install(setting)
  } else if action == "check" {
    sync_bridges.mail_check(setting)
  } else {
    sync_bridges.mail_remove(setting)
  }
}

proc worker(helper: Str, action: Str, core: Bool) -> Result[Unit, Error] {
  let root = env.get_or("BRIDGE_ROOT", "")?
  let setting = sync_bridges.WorkerEnv(root: root, home: env.get_or("HOME", "")?, state_home: env.get_or("XDG_STATE_HOME", "")?,
                                       data_home: env.get_or("XDG_DATA_HOME", "")?, path: env.get_or("PATH", "/bin:/usr/bin")?,
                                       enabled: worker_enabled()?)
  if helper == "claude" {
    sync_bridges.claude_run(setting, action, core)
  } else {
    sync_bridges.pi_run(setting, action, core)
  }
}

proc worker_enabled() -> Result[Bool, Error] {
  let switches = sync_links.read_switches(Path(env.get_or("BRIDGE_ROOT", "")?))?
  switches.get("pi-subagent-bridge")
}

proc usage(message: Str, status: Int) -> Result[Unit, Error] {
  eprint $message
  exit status
}

let helper = args[0]
let rest = args[1..]
if helper == "opencode" and (rest.len() != 1 or rest[0] not in ["remove", "verify-absent"]) {
  usage("sync: OpenCode worker bridge: usage: opencode-worker.py {remove|verify-absent}", 1)?
}
if helper == "mail" and (rest.len() != 1 or rest[0] not in ["check", "install", "remove"]) {
  usage("usage: mail_mcp.py {check|install|remove}", 2)?
}
if helper in ["claude", "pi"] and (rest.len() not in [1, 2] or (rest.len() == 2 and rest[1] != "--core")) {
  usage("sync: " + (if helper == "claude" { "Claude" } else { "Pi" }) + " worker bridge: usage: " + helper + "-worker.py {plan|check|install|remove} [--core]", 1)?
}
let bridge_on = worker_enabled() ?? false
let outcome = if helper == "opencode" {
  opencode(rest[0])
} else if helper == "mail" {
  mail(rest[0])
} else {
  worker(helper, rest[0], rest.len() == 2)
}
match outcome {
  Ok(_) => {
    if helper == "opencode" and rest[0] == "verify-absent" { print "ok: pi-subagent-bridge not registered with OpenCode" }
    if helper == "mail" and rest[0] == "check" { print "ok: agent-mail MCP registered and Intercom installation retired" }
    if helper in ["claude", "pi"] and rest[0] == "check" { print (if bridge_on { "ok: pi-subagent-bridge MCP and dependency current" } else { "ok: pi-subagent-bridge disabled and not registered" }) }
  }
  Err(failure) => {
    eprint $failure.message
    exit 1
  }
}
