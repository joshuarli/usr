##! Normalizes the usage a worker reported without inventing missing categories or costs.

use json_record as records

const REPORTED = ["cost_reported_usd", "total_cost_usd", "cost_usd", "costUSD", "cost"]
const ESTIMATED = ["cost_estimated_usd", "estimated_cost_usd", "estimatedCostUSD"]
const CONTAINERS = ["tokens", "usage", "token_usage", "tokenUsage"]
const TOKENS: Map[List[Str]] = {
  input_tokens: ["input_tokens", "input", "prompt_tokens", "inputTokens"],
  output_tokens: ["output_tokens", "output", "completion_tokens", "outputTokens"],
  reasoning_tokens: ["reasoning_tokens", "reasoning", "reasoning_output_tokens", "reasoningTokens"],
  cache_read_tokens: ["cache_read_tokens", "cache_read", "cached_input_tokens", "cache_read_input_tokens", "cacheRead", "cacheReadTokens"],
  cache_write_tokens: ["cache_write_tokens", "cache_write", "cache_creation_input_tokens", "cacheWrite", "cacheWriteTokens"],
  total_tokens: ["total_tokens", "total", "totalTokens"],
}
const STAMP = rx"^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.(\d{3}))?Z$"

type Cost = {usd: Any, kind: Str}

pure count(source: Map[Any], names: List[Str]) -> Any {
  for name in names {
    let value = records.field(source, name)
    if value is Int { return value when value >= 0 }
    if value is Float { return value when value >= 0.0 }
  }
  null
}

pure container(source: Map[Any], names: List[Str]) -> List[Map[Any]] {
  for name in names {
    let inner = records.object(records.field(source, name))
    return [inner] when inner != null
  }
  []
}

pure tokens_of(native: Map[Any]) -> Any {
  for source in [@container(native, CONTAINERS), native] {
    let tokens: Map[Any] = {[name]: count(source, names) for {key: name, value: names} in TOKENS}
    return tokens when tokens.values() |> any { |value| value != null }
  }
  null
}

pure cost_of(native: Map[Any]) -> Cost? {
  for source in [native, @container(native, ["cost"]), @container(native, ["usage", "tokens", "token_usage", "tokenUsage"])] {
    let reported = count(source, REPORTED)
    return Cost(usd: reported, kind: "reported") when reported != null
    let estimated = count(source, ESTIMATED)
    return Cost(usd: estimated, kind: "estimated") when estimated != null
  }
  null
}

proc epoch_ms(stamp: Str) -> Int? {
  return null when !STAMP.matches(stamp)
  let part = STAMP.captures(stamp)
  let whole = time.from_calendar(part[1].parse_int() ?? 0, part[2].parse_int() ?? 0, part[3].parse_int() ?? 0, hour: part[4].parse_int() ?? 0,
                                 minute: part[5].parse_int() ?? 0, second: part[6].parse_int() ?? 0, utc: true) ?? { |_| return null }
  whole / 1000000 + ((part[7] ?? "0").parse_int() ?? 0)
}

## The usage record of a run that started at a recorded time.
export proc usage(native: Any, started_at: Str?, now: Int) -> Map[Any] {
  let source = records.object(native)
  let tokens: Any = if source == null { null } else { tokens_of(source) }
  let cost = if source == null { null } else { cost_of(source) }
  let estimated = cost != null and cost.kind == "estimated"
  let reported = tokens != null or (cost != null and !estimated)
  let provenance = if reported and estimated { "mixed" } else if reported { "reported" } else if estimated { "estimated" } else { "unknown" }
  let started = if started_at == null { null } else { epoch_ms(started_at) }
  let wall_ms = if started == null { null } else if now < started { 0 } else { now - started }
  {wall_ms, tokens, cost, provenance, native}
}
