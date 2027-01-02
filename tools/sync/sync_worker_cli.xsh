##! The command line of the Claude bridge worker: check the words, run the action and print what the retired Python helper printed.

use sync_bridges

## Builds what a worker reads from the environment and the switchboard, or fails when it cannot.
export type Environment = proc() -> Result[sync_bridges.WorkerEnv, Error]

## Runs the action in words for the Claude bridge worker and returns the exit status: 0, or 1 after printing the failure to standard error. A word count other than one action is a usage error reported as command's usage.
export proc perform(environment: Environment, words: List[Str], command: Str) -> Int {
  if words.len() != 1 {
    eprint f"sync: Claude worker bridge: usage: {command} {{plan|check|install|remove}}"
    return 1
  }
  let outcome = match environment() {
    Ok(ctx) => {
      let ran = sync_bridges.claude_run(ctx, words[0])
      match ran {
        Ok(_) => {
          if words[0] == "check" {
            print (if ctx.enabled { "ok: subagent-bridge MCP registration current" } else { "ok: subagent-bridge disabled and not registered" })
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
