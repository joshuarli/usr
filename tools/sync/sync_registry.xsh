##! The host registry iac renders into this tree: which machines last, and what usr keeps current on each.

## A registry sync cannot use, or a host it must not visit.
export error RegistryError = Invalid

## Whether a machine is kept or replaced.
export enum Lifecycle: Str { Static = "static", Ephemeral = "ephemeral" }

## What usr keeps current on a machine: its own checkout and home, or the repositories in Stuff's catalog.
export enum Duty: Str { UsrItself = "usr", Checkouts = "checkouts" }

## One registered machine; `tailnet` is null for one reached some other way.
export type Machine = {name: Str, tailnet: Str?, lifecycle: Lifecycle, retiring: Bool, reconcile: List[Duty]}

## A machine a fleet run leaves alone, and why.
export type Excluded = {host: Str, reason: Str}

type Registry = {schema: Int, kind: Str, source: Str, hosts: List[Machine]}

const LOCATION = "tools/sync/hosts.json"
const RENDER = "render it with 'bin/iac render --scope usr' in iac"

## Read every registered machine, in registry order.
export proc read(root: Path) -> Result[List[Machine], Error] {
  let raw = match fp"{root}/{LOCATION}".read_text() {
    Ok(text) => text
    Err(_) => { return Err(RegistryError.Invalid(f"cannot read {LOCATION}; {RENDER}")) }
  }
  let decoded = try { json.decode(raw)?.require(Registry)? }
  let registry = match decoded {
    Ok(found) => found
    Err(_) => { return Err(RegistryError.Invalid(f"{LOCATION} is not a host registry; {RENDER}")) }
  }
  return Err(RegistryError.Invalid(f"{LOCATION} has schema {registry.schema}, and this sync reads schema 1")) when registry.schema != 1 or registry.kind != "usr-hosts"
  Ok(registry.hosts)
}

## Why a machine is not kept current for `duty`, or null when it is.
export pure reason(machine: Machine, duty: Duty) -> Str? {
  if machine.retiring {
    "retiring"
  } else if machine.lifecycle != .Static {
    f"{machine.lifecycle}"
  } else if duty not in machine.reconcile or machine.tailnet == null {
    "not kept current by usr"
  } else {
    null
  }
}

## The machines `duty` covers, limited to `names` when any are given. Naming a machine never overrides the registry.
export proc select(machines: List[Machine], duty: Duty, names: List[Str]) -> Result[List[Machine], Error] {
  let known = [machine.name for machine in machines]
  let unknown = [name for name in names if name not in known]
  return Err(RegistryError.Invalid(f"not in {LOCATION}: {unknown.join(separator: ", ")}")) when unknown.len() > 0
  for machine in machines {
    if machine.name in names {
      if let why = reason(machine, duty) {
        return Err(RegistryError.Invalid(f"{machine.name} is {why}; its record is in iac's inventory/hosts.toml"))
      }
    }
  }
  let selected = [machine for machine in machines if reason(machine, duty) == null and (names.len() == 0 or machine.name in names)]
  return Err(RegistryError.Invalid(f"{LOCATION} has no machine to sync")) when selected.len() == 0
  Ok(selected)
}

## The machines `duty` leaves alone.
export pure excluded(machines: List[Machine], duty: Duty) -> List[Excluded] {
  [Excluded(host: machine.name, reason: reason(machine, duty) ?? "") for machine in machines if reason(machine, duty) != null]
}
