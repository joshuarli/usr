##! Extract resolved model evidence from Codex rollout and agy transcript logs.

## Recorded model evidence level ("requested" or "resolved") and source path.
export type ModelEvidence = {
  level: Str,
  requested: Str,
  resolved: Str?,
  resolved_effort: Str?,
  source: Str?,
}

proc opt_str(table: Map[Any], key: Str) -> Str? {
  match table.get(key) {
    Ok(value) => match value.require(Str) {
      Ok(text) => if text != "" { text } else { null }
      Err(_) => null
    }
    Err(_) => null
  }
}

proc opt_map(table: Map[Any], key: Str) -> Map[Any]? {
  match table.get(key) {
    Ok(value) => match value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => null
    }
    Err(_) => null
  }
}

proc home_dir() -> Path? {
  let raw = env.get("HOME") ?? ""
  if raw == "" { null } else { Path(raw) }
}

proc codex_home() -> Path? {
  let override = env.get("CODEX_HOME") ?? ""
  if override != "" { return Path(override) }
  if let home = home_dir() { return fp"{home}/.codex" }
  null
}

proc agy_home() -> Path? {
  let override = env.get("ANTIGRAVITY_HOME") ?? ""
  if override != "" { return Path(override) }
  if let home = home_dir() { return fp"{home}/.gemini/antigravity-cli" }
  null
}

proc find_codex_rollout(directory: Path, suffix: Str) -> Path? {
  let listing = match fs.children(directory, stat: true) {
    Ok(entries) => entries |> collect()
    Err(_) => { return null }
  }
  for child in listing {
    if child.kind == "dir" {
      if let found = find_codex_rollout(child.path, suffix) {
        return found
      }
    } else if child.name.starts_with("rollout-") and child.name.ends_with(suffix) {
      return child.path
    }
  }
  null
}

## Extract resolved model evidence from Codex rollout JSONL text.
export proc parse_codex_rollout_text(text: Str, requested: Str, source: Str) -> ModelEvidence {
  var resolved: Str? = null
  var resolved_effort: Str? = null
  for line in text.lines() {
    let trimmed = line.trim()
    if trimmed == "" or !trimmed.starts_with("{") { continue }
    let decoded = match json.decode(trimmed) {
      Ok(value) => match value.require(Map[Any]) {
        Ok(table) => table
        Err(_) => { continue }
      }
      Err(_) => { continue }
    }
    let kind = opt_str(decoded, "type") ?? ""
    if kind == "turn_context" {
      if let payload = opt_map(decoded, "payload") {
        if let model = opt_str(payload, "model") { resolved = model }
        if let effort = opt_str(payload, "effort") { resolved_effort = effort }
      }
    } else if kind == "event_msg" {
      if let payload = opt_map(decoded, "payload") {
        if let settings = opt_map(payload, "thread_settings") {
          if let model = opt_str(settings, "model") { resolved = model }
          if let effort = opt_str(settings, "reasoning_effort") { resolved_effort = effort }
        }
      }
    }
    if let top_model = opt_str(decoded, "model") {
      resolved = top_model
      let top_effort = if let eff = opt_str(decoded, "effort") { eff } else { opt_str(decoded, "reasoning_effort") }
      if top_effort != null {
        resolved_effort = top_effort
      }
    }
  }
  if let found = resolved {
    return ModelEvidence(
      level: "resolved",
      requested: requested,
      resolved: found,
      resolved_effort: resolved_effort,
      source: source,
    )
  }
  ModelEvidence(
    level: "requested",
    requested: requested,
    resolved: null,
    resolved_effort: null,
    source: null,
  )
}

## Extract resolved model evidence from agy transcript_full.jsonl text.
export proc parse_agy_transcript_text(text: Str, requested: Str, source: Str) -> ModelEvidence {
  var resolved: Str? = null
  for line in text.lines() {
    let trimmed = line.trim()
    if trimmed == "" or !trimmed.starts_with("{") { continue }
    let decoded = match json.decode(trimmed) {
      Ok(value) => match value.require(Map[Any]) {
        Ok(table) => table
        Err(_) => { continue }
      }
      Err(_) => { continue }
    }
    if let model = opt_str(decoded, "model") {
      resolved = model
    }
  }
  if let found = resolved {
    return ModelEvidence(
      level: "resolved",
      requested: requested,
      resolved: found,
      resolved_effort: null,
      source: source,
    )
  }
  ModelEvidence(
    level: "requested",
    requested: requested,
    resolved: null,
    resolved_effort: null,
    source: null,
  )
}

## Collect model evidence from local Codex or agy transcript directories.
export proc collect_local(harness: Str, requested: Str, thread_id: Str?, conversation_id: Str?) -> ModelEvidence {
  let fallback = ModelEvidence(
    level: "requested",
    requested: requested,
    resolved: null,
    resolved_effort: null,
    source: null,
  )
  if harness == "codex" {
    let id = if let value = thread_id { value } else { return fallback }
    let base = if let dir = codex_home() { dir } else { return fallback }
    let suffix = f"-{id}.jsonl"
    let found_sessions = find_codex_rollout(fp"{base}/sessions", suffix)
    let found = if found_sessions != null { found_sessions } else { find_codex_rollout(fp"{base}/archived_sessions", suffix) }
    let location = if let resolved_path = found { resolved_path } else { return fallback }
    let text = match location.read_text() {
      Ok(content) => content
      Err(_) => { return fallback }
    }
    return parse_codex_rollout_text(text, requested, location.display())
  }
  let id = if let value = conversation_id { value } else { return fallback }
  let base = if let dir = agy_home() { dir } else { return fallback }
  let location = fp"{base}/brain/{id}/.system_generated/logs/transcript_full.jsonl"
  let text = match location.read_text() {
    Ok(content) => content
    Err(_) => { return fallback }
  }
  parse_agy_transcript_text(text, requested, location.display())
}
