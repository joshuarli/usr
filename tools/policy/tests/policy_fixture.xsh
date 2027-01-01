##! Shared fixtures for the policy tests: policies in chosen switch states and checkouts holding rendered projections.

use capabilities as caps
use generate_core
use policy_data as data
use policy_json
use xsh_test

type RoutePin = {executor: Str, providerID: data.PiProvider?, provider: Str?, model: Str, effort: data.Effort, runtimeVersion: Str?}

## The projected native pin reference.
export const PINS_PATH = "dotfiles/base/.agents/skills/orchestrate/references/pins.md"
## The projected delegation skill.
export const SKILL_PATH = "dotfiles/base/.agents/skills/orchestrate/SKILL.md"
## The bridge manual with its routing table.
export const BRIDGE_README = "tools/subagent-bridge/README.md"
## The JSON export of the policy.
export const JSON_PATH = "tools/policy/policy.generated.json"

## Every switch with the same value.
export pure all_switches(value: Bool) -> List[data.SwitchState] {
  [data.SwitchState(id:, on: value) for id in data.SWITCHES]
}

## Every switch on.
export pure enabled() -> data.Policy {
  data.policy_for(all_switches(true), data.ROUTE_IDS)
}

## Every switch on except those named.
export pure without(names: List[data.Switch]) -> data.Policy {
  var switches = all_switches(true)
  for name in names { switches = data.with_switch(switches, name, false) }
  data.policy_for(switches, data.ROUTE_IDS)
}

## The switches and route order of a policy as harnesses.json text.
export pure switches_json(policy: data.Policy) -> Result[Str, Error] {
  let order = f"    \"{data.ROUTE_ORDER}\": {json.encode([f"{id}" for id in policy.routeOrder])?}"
  Ok("{\n" + [@[f"    \"{state.id}\": {state.on}" for state in policy.switches], order].join(",\n") + "\n}\n")
}

## Writes a policy's projections and switches below root and returns the paths.
export proc populate(source: Path, root: Path, policy: data.Policy) -> Result[List[Str], Error] {
  let outputs = generate_core.render_outputs(source, policy)?
  for output in outputs {
    let path = fp"{root}/{output.path}"
    path.dirname().mkdir(parents: true)?
    path.write(output.content)?
  }
  let bootstrap = generate_core.BOOTSTRAP
  fp"{root}/{bootstrap}".write(fp"{source}/{bootstrap}".read_text()?)?
  fp"{root}/harnesses.json".write(switches_json(policy)?)?
  Ok([output.path for output in outputs])
}

## The rendered content of one path.
export pure content(outputs: List[generate_core.Output], path: Str) -> Result[Str, Error] {
  for output in outputs {
    return Ok(output.content) when output.path == path
  }
  Err(xsh_test.TestError.Failed(f"no output for {path}"))
}

## The text between one block's markers.
export pure block(text: Str, name: Str) -> Result[Str, Error] {
  let parts = text.split(f"<!-- policy:begin {name} -->")
  return Err(xsh_test.TestError.Failed(f"{parts.len() - 1} {name} blocks")) when parts.len() != 2
  Ok(parts[1].split(f"<!-- policy:end {name} -->")[0])
}

## The contents of every path below root, in order.
export proc snapshot(root: Path, paths: List[Str]) -> Result[List[Str], Error] {
  Ok([fp"{root}/{path}".read_text()? for path in paths])
}

## Fails unless rendering is refused with a message containing needle.
export proc refused(label: Str, outcome: Result[List[generate_core.Output], Error], needle: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => xsh_test.expect(false, f"{label}: rendered instead of refusing")
    Err(failure) => xsh_test.has(label, failure.message, needle)
  }
}

pure fx_provider(name: Str?) -> data.FxProvider {
  if name == "gateway" { data.FxGateway } else { data.FxGo }
}

pure xfx_provider(name: Str?) -> data.XfxProvider {
  if name == "gateway" { data.XfxGateway } else if name == "openrouter" { data.XfxOpenRouter } else if name == "subscription" { data.XfxSubscriptionProvider } else { data.XfxGo }
}

pure route_of(pin: RoutePin) -> data.Route {
  match pin.executor {
    "codex" => data.CodexRoute(data.ModelPin(model: pin.model, effort: pin.effort))
    "fx" => data.FxRoute(data.FxPin(provider: fx_provider(pin.provider), model: pin.model, effort: pin.effort, runtimeVersion: pin.runtimeVersion ?? ""))
    "xfx" => data.XfxRoute(data.XfxPin(provider: xfx_provider(pin.provider), model: pin.model, effort: pin.effort, runtimeVersion: pin.runtimeVersion ?? ""))
    else => data.PiRoute(data.PiPin(providerID: pin.providerID ?? .GoProvider, id: pin.model, variant: pin.effort))
  }
}

## The JSON export of a policy as an editable document.
export proc document(policy: data.Policy) -> Result[Any, Error] {
  json.decode(policy_json.policy_json(policy, caps.capabilities())?)
}

## The policy an edited JSON export describes, under the given switches.
export proc from_document(doc: Any, switches: List[data.SwitchState]) -> Result[data.Policy, Error] {
  let order = json.get(doc, ["routeOrder"], null).require(List[data.RouteId])?
  let routes = json.get(doc, ["rootRoutes"], null).require(Map[List[RoutePin]])?
  Ok(data.Policy(switches:, routeOrder: order, routes: {[tier]: [route_of(pin) for pin in routes[tier]] for tier in routes.keys()},
    devinSession: json.get(doc, ["devinSession"], null).require(data.DevinSession)?, pins: doc.require(data.Pins)?))
}
