##! Report harness lifecycle capabilities an enabled harness has not demonstrated, as the retired Python `capabilities.py --doctor` did.

use sync_json_text

const STATUSES = ["verified", "manual", "unverified", "unsupported"]
## The switches in harnesses.json that turn on a feature rather than a harness.
export const FEATURE_SWITCHES = ["subagent-bridge", "devin-free", "fx-worker", "xfx-worker", "codex-bridge-worker", "vercel-token-pass", "pi-codex-api", "xfx-subscription"]

## The member of harnesses.json that ranks the bridge routes and is no switch.
export const ROUTE_ORDER = "bridge-route-order"

## An inventory the doctor refuses to read.
export error CapabilityError = Invalid

proc invalid(message: Str) -> Error {
  CapabilityError.Invalid(message)
}

proc document(location: Path) -> Result[Str, Error] {
  match location.read_text() {
    Ok(text) => Ok(text)
    Err(failure) => {
      if "not valid UTF-8" in failure.message { return Err(invalid(f"{location} is not UTF-8: {failure.message}")) }
      Err(invalid(f"cannot read {location}: {failure.message}"))
    }
  }
}

proc harness_order(switches: Path) -> Result[List[Str], Error] {
  let text = document(switches)?
  let found = match sync_json_text.tokens(text) {
    Ok(tokens) => tokens
    Err(failure) => { return Err(invalid(f"invalid JSON in {switches}: {failure.message}")) }
  }
  return Err(invalid("harnesses.json must map every harness to a boolean")) when found[0].kind != "{"
  var names: List[Str] = []
  for member in sync_json_text.members(found, 0) {
    continue when member.key == ROUTE_ORDER
    let value = found[member.value]
    return Err(invalid("harnesses.json must map every harness to a boolean")) when value.kind != "lit" or value.text == "null"
    if member.key not in FEATURE_SWITCHES { names = names.push(member.key) }
  }
  Ok(names)
}

proc text_of(object: Map[Any], name: Str) -> Str? {
  match object.get(name) {
    Ok(value) => match value.require(Str) {
      Ok(text) => text
      Err(_) => null
    }
    Err(_) => null
  }
}

## One `HARNESS: unverified LABEL, ...` line per enabled harness, in switchboard order.
export proc unverified(policy: Path, switches: Path) -> Result[List[Str], Error] {
  let order = harness_order(switches)?
  let states = json.read(switches)?.require(Map[Any])?
  let enabled = {name: states[name] == true for name in order}
  let raw = match json.decode(document(policy)?) {
    Ok(value) => value
    Err(failure) => { return Err(invalid(f"invalid JSON in {policy}: {failure.message}")) }
  }
  let inventory = match raw.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Err(invalid("policy snapshot has no capability inventory")) }
  }
  let capabilities = match inventory.get("capabilities") {
    Ok(value) => match value.require(List[Any]) {
      Ok(found) => found
      Err(_) => { return Err(invalid("policy snapshot has no capability inventory")) }
    }
    Err(_) => { return Err(invalid("policy snapshot has no capability inventory")) }
  }
  var labels: List[Str] = []
  var statuses: List[Map[Str]] = []
  for item in capabilities {
    let capability = match item.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return Err(invalid("capability entry must be an object")) }
    }
    let id = if let found = text_of(capability, "id") { found } else { return Err(invalid("capability entry needs an id and label")) }
    let label = if let found = text_of(capability, "label") { found } else { return Err(invalid("capability entry needs an id and label")) }
    let declared = match capability.get("status") {
      Ok(value) => match value.require(Map[Any]) {
        Ok(found) => found
        Err(_) => { return Err(invalid(f"capability {id} does not cover every harness")) }
      }
      Err(_) => { return Err(invalid(f"capability {id} does not cover every harness")) }
    }
    return Err(invalid(f"capability {id} does not cover every harness")) when declared.keys().to_set() != order.to_set()
    var status: Map[Str] = {}
    for pair in declared {
      let value = pair.value.require(Str) ?? ""
      return Err(invalid(f"capability {id} has an invalid status")) when value not in STATUSES
      status = status.set(pair.key, value)
    }
    let evidence: Map[Any] = match capability.get("evidence") {
      Ok(value) => match value.require(Map[Any]) {
        Ok(found) => found
        Err(_) => {
          if json.encode(value)? != "null" { return Err(invalid(f"capability {id} has malformed evidence")) }
          {}
        }
      }
      Err(_) => {}
    }
    for pair in status {
      if pair.value != "verified" { continue }
      let named = text_of(evidence, pair.key) ?? ""
      return Err(invalid(f"capability {id} marks a harness verified without a named check")) when named == ""
    }
    for key in evidence.keys() {
      return Err(invalid(f"capability {id} names an unknown harness in evidence")) when key not in status
    }
    labels = labels.push(label)
    statuses = statuses.push(status)
  }
  var lines: List[Str] = []
  for harness in order {
    if !(enabled.get(harness) ?? false) { continue }
    var missing: List[Str] = []
    var index = 0
    while index < labels.len() {
      if (statuses[index].get(harness) ?? "") == "unverified" { missing = missing.push(labels[index]) }
      index += 1
    }
    if missing.len() > 0 { lines = lines.push(f"{harness}: unverified {missing.join(separator: ", ")}") }
  }
  Ok(lines)
}
