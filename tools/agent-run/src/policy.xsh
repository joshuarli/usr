##! Resolve model tiers and enforce prohibited model families from usr's generated policy.

## Policy resolution and enforcement errors.
export error PolicyError = Invalid | Prohibited | Disabled

## Resolved model and effort target for a harness run.
export type ResolvedTarget = {
  harness: Str,
  tier: Str?,
  model: Str,
  effort: Str?,
}

const VALID_TIERS = ["scout", "mechanic", "worker", "expert"]

proc policy_path(root: Path) -> Path {
  let override = env.get("AGENT_RUN_POLICY") ?? ""
  if override != "" { Path(override) } else { fp"{root}/tools/policy/policy.generated.json" }
}

proc load_raw(root: Path) -> Result[Map[Any], Error] {
  let location = policy_path(root)
  let text = match location.read_text() {
    Ok(content) => content
    Err(failure) => { return Err(PolicyError.Invalid(f"cannot read model policy at {location.display()}: {failure.message}")) }
  }
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(failure) => { return Err(PolicyError.Invalid(f"invalid JSON in model policy {location.display()}: {failure.message}")) }
  }
  match decoded.require(Map[Any]) {
    Ok(table) => Ok(table)
    Err(_) => Err(PolicyError.Invalid(f"model policy {location.display()} must be a JSON object"))
  }
}

proc string_list(table: Map[Any], key: Str) -> Result[List[Str], Error] {
  let raw = match table.get(key) {
    Ok(value) => value
    Err(_) => { return Err(PolicyError.Invalid(f"model policy missing key: {key}")) }
  }
  let items = match raw.require(List[Any]) {
    Ok(found) => found
    Err(_) => { return Err(PolicyError.Invalid(f"model policy key {key} must be a list")) }
  }
  var out: List[Str] = []
  for item in items {
    let text = match item.require(Str) {
      Ok(found) => found
      Err(_) => { return Err(PolicyError.Invalid(f"model policy key {key} must contain strings")) }
    }
    out = out.push(text)
  }
  Ok(out)
}

proc map_field(table: Map[Any], key: Str) -> Result[Map[Any], Error] {
  let raw = match table.get(key) {
    Ok(value) => value
    Err(_) => { return Err(PolicyError.Invalid(f"model policy missing key: {key}")) }
  }
  match raw.require(Map[Any]) {
    Ok(found) => Ok(found)
    Err(_) => Err(PolicyError.Invalid(f"model policy key {key} must be an object"))
  }
}

proc opt_str_field(table: Map[Any], key: Str) -> Result[Str?, Error] {
  match table.get(key) {
    Ok(raw) => {
      if raw == null { return Ok(null) }
      match raw.require(Str) {
        Ok(found) => Ok(found)
        Err(_) => Err(PolicyError.Invalid(f"model policy key {key} must be a string"))
      }
    }
    Err(_) => Ok(null)
  }
}

proc str_field(table: Map[Any], key: Str) -> Result[Str, Error] {
  let raw = match table.get(key) {
    Ok(value) => value
    Err(_) => { return Err(PolicyError.Invalid(f"model policy missing key: {key}")) }
  }
  match raw.require(Str) {
    Ok(found) => Ok(found)
    Err(_) => Err(PolicyError.Invalid(f"model policy key {key} must be a string"))
  }
}

## Return true when model matches any prohibited model family or effort variant.
export pure is_banned_model(model: Str, banned: List[Str]) -> Bool {
  let lower = model.trim().lower()
  let segments = lower.split("/")
  for family in banned {
    let needle = family.trim().lower()
    if needle == "" { continue }
    for segment in segments {
      let matched = segment == needle or segment.starts_with(needle + "-") or segment.starts_with(needle + ":") or segment.starts_with(needle + "_")
      if matched {
        return true
      }
    }
  }
  false
}

proc check_harness_enabled(data: Map[Any], harness: Str) -> Result[Unit, Error] {
  let switches = map_field(data, "harnesses")?
  let switch_key = if harness == "agy" { "antigravity" } else { harness }
  let raw = match switches.get(switch_key) {
    Ok(value) => value
    Err(_) => { return Err(PolicyError.Invalid(f"model policy missing harness switch: {switch_key}")) }
  }
  let enabled = match raw.require(Bool) {
    Ok(flag) => flag
    Err(_) => { return Err(PolicyError.Invalid(f"model policy harness switch {switch_key} must be boolean")) }
  }
  if !enabled {
    return Err(PolicyError.Disabled(f"harness {harness} ({switch_key}) is disabled in harnesses.json"))
  }
  Ok()
}

## Resolve a harness tier or explicit model against usr's generated model policy.
export proc resolve(root: Path, harness: Str, tier: Str?, model: Str?, effort: Str?) -> Result[ResolvedTarget, Error] {
  let data = load_raw(root)?
  check_harness_enabled(data, harness)?
  let banned = string_list(data, "bannedModels")?
  var resolved_model = ""
  var resolved_effort: Str? = effort
  if let chosen_tier = tier {
    if !(chosen_tier in VALID_TIERS) {
      return Err(PolicyError.Invalid(f"unknown tier: {chosen_tier} (expected one of " + VALID_TIERS.join(separator: ", ") + ")"))
    }
    if harness == "codex" {
      let codex = map_field(data, "codexNative")?
      let entry = map_field(codex, chosen_tier)?
      resolved_model = str_field(entry, "model")?
      resolved_effort = str_field(entry, "effort")?
    } else if harness == "agy" {
      let agy = map_field(data, "antigravityDirect")?
      let tiers = map_field(agy, "tiers")?
      let entry = map_field(tiers, chosen_tier)?
      resolved_model = str_field(entry, "model")?
      resolved_effort = str_field(entry, "effort")?
    } else if harness == "claude" {
      let claude = map_field(data, "claudeNative")?
      let entry = map_field(claude, chosen_tier)?
      resolved_model = str_field(entry, "model")?
      resolved_effort = opt_str_field(entry, "effort")?
    } else {
      return Err(PolicyError.Invalid(f"unsupported harness: {harness}"))
    }
  } else if let chosen_model = model {
    resolved_model = chosen_model.trim()
    if resolved_model == "" {
      return Err(PolicyError.Invalid("--model must not be empty"))
    }
  } else {
    return Err(PolicyError.Invalid("specify either --tier or --model"))
  }
  if is_banned_model(resolved_model, banned) {
    return Err(PolicyError.Prohibited(f"model {resolved_model} belongs to a prohibited model family in usr policy"))
  }
  if harness == "agy" {
    let agy = map_field(data, "antigravityDirect")?
    let tiers = map_field(agy, "tiers")?
    var allowed: List[Str] = []
    for t in VALID_TIERS {
      let entry = map_field(tiers, t)?
      allowed = allowed.push(str_field(entry, "model")?)
    }
    if !(resolved_model in allowed) {
      return Err(PolicyError.Prohibited("AGY delegated lanes must use an approved Helium tier; Neon is reserved for coordinator/god sessions"))
    }
  }
  Ok(ResolvedTarget(harness: harness, tier: tier, model: resolved_model, effort: resolved_effort))
}
