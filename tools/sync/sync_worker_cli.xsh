##! The command line of the Claude and Pi bridge workers: check the words, run the action and print what the retired Python helpers printed.

use sync_bridges

## Builds what a worker reads from the environment and the switchboard, or fails when it cannot.
export type Environment = proc() -> Result[sync_bridges.WorkerEnv, Error]

pure label(helper: Str) -> Str {
  if helper == "claude" { "Claude" } else { "Pi" }
}

## Runs the action in words (an action, then an optional `--core`) for helper, `claude` or `pi`, and returns the exit status: 0, or 1 after printing the failure to standard error. A wrong word count or a third word other than `--core` is a usage error reported as command's usage.
export proc perform(environment: Environment, helper: Str, words: List[Str], command: Str) -> Int {
  if words.len() not in [1, 2] or (words.len() == 2 and words[1] != "--core") {
    eprint f"sync: {label(helper)} worker bridge: usage: {command} {{plan|check|install|remove}} [--core]"
    return 1
  }
  let outcome = match environment() {
    Ok(ctx) => {
      let ran = if helper == "claude" { sync_bridges.claude_run(ctx, words[0], words.len() == 2) } else { sync_bridges.pi_run(ctx, words[0], words.len() == 2) }
      match ran {
        Ok(_) => {
          if words[0] == "check" {
            print (if ctx.enabled { "ok: pi-subagent-bridge MCP and dependency current" } else { "ok: pi-subagent-bridge disabled and not registered" })
          }
          Ok()
        }
        Err(failure) => Err(failure)
      }
    }
    Err(failure) => Err(failure)
  }
  match outcome {
    Ok(_) => 0
    Err(failure) => {
      eprint $failure.message
      1
    }
  }
}
