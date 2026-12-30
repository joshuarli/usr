##! Changes one checkout switch, regenerates its projections and stages exactly the files that changed.

use claim_core
use generate_core
use policy_data as data

## A switch that cannot be changed safely.
export error ToggleError = Refused

## The value a switch ended at and the paths that were staged.
export type Change = {enabled: Bool, paths: List[Str]}

type Current = {config: Str, switches: List[data.SwitchState], order: List[data.RouteId]}

const CONFIG = "harnesses.json"
const PI_CODE_MODE = "tools/pi/codemode-policy.json"

pure refused(message: Str) -> Error {
  ToggleError.Refused(message)
}

proc git(root: Path, argv: List[Str]) -> Result[Str, Error] {
  let result = run.capture --text --timeout=10s git --literal-pathspecs -C $root @argv?
  return Err(refused(f"git {argv[0]} failed: {result.stderr.trim()}")) when !result.status.ok
  Ok(result.stdout)
}

# A toggle over a conflicting claim or stale projections would stage someone else's pending policy change.
proc current_switches(root: Path) -> Result[Current, Error] {
  let gate = claim_core.gate_generate(root, time.now())
  return Err(refused(gate.message)) when !gate.proceed
  for notice in gate.notices { eprint f"policy toggle: {notice}" }
  let config = fp"{root}/{CONFIG}".read_text()?
  let switches = data.parse_switches(config)?
  let order = data.parse_route_order(config)?
  let stale = [output.path for output in generate_core.changed(generate_core.render_outputs(root, data.policy_for(switches, order))?)]
  return Err(refused("Stale policy outputs; run make generate, review and stage the outputs before toggling:\n" + stale.join("\n"))) when stale != []
  Ok(Current(config:, switches:, order:))
}

# Adding a whole file stages every edit in it, so an affected file with unstaged or untracked work is refused.
proc stage(root: Path, outputs: List[generate_core.Output]) -> Result[List[Str], Error] {
  let paths = [output.path for output in generate_core.changed(outputs)]
  let _ = git(root, ["ls-files", "--error-unmatch", "--", @paths])?
  let dirty = git(root, ["diff", "--name-only", "--", @paths])?.trim()
  return Err(refused("Stage or stash unstaged changes to these toggle paths first:\n" + dirty)) when dirty != ""
  let _ = generate_core.write_outputs(root, outputs)?
  let _ = git(root, ["add", "--", @paths])?
  Ok(paths)
}

proc with_boolean(text: Str, key: Str, value: Bool, path: Str) -> Result[Str, Error] {
  let found = regex.compile(f"\"{key}\"\\s*:\\s*(true|false)\\b")?.find(text)
  return Err(refused(f"{path} must contain one {key} boolean")) when found.len() != 1
  let member = found[0].text
  Ok(text.replace(member, with: rx"(true|false)$".replace(member, with: f"{value}")))
}

## Sets a switch, or flips it when no value is given. Choosing its current value changes nothing.
export proc set_switch(root: Path, id: data.Switch, value: Bool?) -> Result[Change, Error] {
  let current = current_switches(root)?
  let enabled = value ?? !data.on(current.switches, id)
  return Ok(Change(enabled, [])) when enabled == data.on(current.switches, id)
  let content = with_boolean(current.config, f"{id}", enabled, CONFIG)?
  let config = generate_core.Output(path: CONFIG, content:, previous: current.config)
  let projections = generate_core.render_outputs(root, data.policy_for(data.with_switch(current.switches, id, enabled), current.order))?
  Ok(Change(enabled, stage(root, [config, @projections])?))
}

## Flips whether qualified Pi profiles use Code Mode. This switch has no projections.
export proc toggle_pi_code_mode(root: Path) -> Result[Change, Error] {
  let _ = current_switches(root)?
  let previous = fp"{root}/{PI_CODE_MODE}".read_text()?
  let before = json.get(json.decode(previous) ?? null, ["enabled"], null).require(Bool) ?? { |_|
    return Err(refused(f"{PI_CODE_MODE} must contain one enabled boolean"))
  }
  let content = with_boolean(previous, "enabled", !before, PI_CODE_MODE)?
  Ok(Change(!before, stage(root, [generate_core.Output(path: PI_CODE_MODE, content:, previous:)])?))
}
