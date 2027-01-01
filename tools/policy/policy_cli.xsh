##! The policy commands: generate the projections, change a switch, choose the bridge runtime.

use capabilities as caps
use claim_core
use generate_core
use policy_data as data
use policy_json
use toggle_core

const USAGE = r"""
usage: sh tools/policy/policy.sh COMMAND

  generate            write every projection of the model policy that changed, and print its path
  generate --check    list stale projections and exit 1 if there are any; write nothing
  generate --json     print the policy as JSON
  generate --contracts  list contract paths, startup adapters and the lean byte limit as JSON
  toggle SWITCH       flip subagent-bridge, devin-free, codex-bridge-worker or pi-code-mode
  runtime fx          admit new bridge work to the FX routes (fx-worker: true)
  runtime pi          keep new bridge work off FX (fx-worker: false); admitted FX sessions continue

toggle and runtime regenerate and stage the projections. Choosing the current runtime changes nothing.
To change which route comes first, edit bridge-route-order in harnesses.json and run generate.
"""

proc checkout_policy(root: Path) -> Result[data.Policy, Error] {
  let config = fp"{root}/harnesses.json".read_text()?
  Ok(data.policy_for(data.parse_switches(config)?, data.parse_route_order(config)?))
}

proc usage(code: Int) -> Result[Int, Error] {
  let text = USAGE.trim() + "\n"
  if code == 0 { io.write_stdout(text)? } else { io.write_stderr(text)? }
  Ok(code)
}

proc check(root: Path) -> Result[Int, Error] {
  let stale = generate_core.changed(generate_core.render_outputs(root, checkout_policy(root)?)?)
  for output in stale { eprint f"Stale policy output: {output.path}; run make generate" }
  Ok(if stale == [] { 0 } else { 1 })
}

proc generate(root: Path) -> Result[Int, Error] {
  let gate = claim_core.gate_generate(root, time.now())
  if !gate.proceed {
    eprint (gate.message)
    return Ok(1)
  }
  for notice in gate.notices { eprint f"policy generation: {notice}" }
  for path in generate_core.write_outputs(root, generate_core.render_outputs(root, checkout_policy(root)?)?)? { print $path }
  Ok(0)
}

proc toggle(root: Path, name: Str) -> Result[Int, Error] {
  let outcome = match name {
    "pi-code-mode" => {
      let change = toggle_core.toggle_pi_code_mode(root)?
      let state = if change.enabled { "on for qualified Pi profiles" } else { "off for managed Pi profiles" }
      f"Pi Code Mode {state}; staged {change.paths.len()} files."
    }
    "devin-free" => {
      let change = toggle_core.set_switch(root, .DevinFree, null)?
      let mode = if change.enabled { "free mode (SWE-2.1 Max only)" } else { "native Fusion" }
      f"Devin {mode}; staged {change.paths.len()} files. subagent-bridge stays banned for Devin."
    }
    else => {
      let change = toggle_core.set_switch(root, name.require(data.Switch)?, null)?
      f"{name} {if change.enabled { "enabled" } else { "disabled" }}; staged {change.paths.len()} files."
    }
  }
  print $outcome
  Ok(0)
}

proc runtime(root: Path, name: Str) -> Result[Int, Error] {
  let change = toggle_core.set_switch(root, .FxWorker, name == "fx")?
  let active = data.fx_worker_enabled(checkout_policy(root)?.switches)
  let routes = if active { "active" } else if change.enabled { "inactive until fx and opencode-go are enabled" } else { "inactive" }
  print f"fx-worker: {change.enabled}; FX bridge routes {routes}; staged {change.paths.len()} files."
  Ok(0)
}

## Runs one policy command on a checkout and returns its exit status.
export proc run_cli(argv: List[Str], root: Path) -> Result[Int, Error] {
  match argv {
    ["-h"] | ["--help"] => usage(0)
    ["generate"] => generate(root)
    ["generate", "--check"] => check(root)
    ["generate", "--contracts"] => {
      let normal = {[f"{c.parent}"]: c.path for c in generate_core.NORMAL_CONTRACTS}
      let lean = {[f"{c.parent}"]: c.path for c in generate_core.LEAN_CONTRACTS}
      let entries = {codex: "dotfiles/base/.codex/AGENTS.override.md", claude: "dotfiles/base/.claude/CLAUDE.md",
                     omp: "dotfiles/base/.omp/agent/AGENTS.md"}
      print (json.encode({normal: normal, lean: lean, entries: entries, bootstrap: generate_core.BOOTSTRAP,
                          child: generate_core.CHILD_CONTRACT, river: generate_core.RIVER_CONTRACT,
                          lean_limit: generate_core.LEAN_LIMIT})?)
      Ok(0)
    }
    ["generate", "--json"] => {
      io.write_stdout(policy_json.policy_json(checkout_policy(root)?, caps.capabilities())?)?
      Ok(0)
    }
    ["toggle", "subagent-bridge" | "devin-free" | "codex-bridge-worker" | "pi-code-mode"] => toggle(root, argv[1])
    ["runtime", "fx" | "pi"] => runtime(root, argv[1])
    else => usage(2)
  }
}
