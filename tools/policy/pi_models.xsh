##! The Pi model overlays the policy pins, and the check that the authored template matches them.

use policy_data as data
use sync_json_text as json_text

## A template that differs from the pinned overlays.
export error OverlayError = Invalid

const SCHEMA = "https://pi.dev/schemas/models.schema.json"
# A built-in provider supplies its own endpoint, so the gateway overlay names none. The gateway is metered by
# subscription, so its cost is zero and the bridge's Token Pass guard refuses any other key or endpoint.
pure overlays() -> Map[Any] { {
  "opencode-go": {
    id: "muse-ember-1.1", api: "openai-responses", baseUrl: "https://opencode.ai/inference/go/openai/v1", reasoning: true,
    input: ["text", "image"], cost: {input: 0.07, output: 0.35, cacheRead: 0.002, cacheWrite: 0},
    contextWindow: 1048576, maxTokens: 270000,
    thinkingLevelMap: {off: null, minimal: "minimal", low: "low", medium: "medium", high: "high", xhigh: "xhigh", max: "max"},
  },
  "vercel-ai-gateway": {
    id: data.CHECKPOINT, api: "anthropic-messages", reasoning: true,
    input: ["text", "image"], cost: {input: 0, output: 0, cacheRead: 0, cacheWrite: 0},
    contextWindow: 1048576, maxTokens: 262144,
    thinkingLevelMap: {off: "none", minimal: null, low: "low", medium: null, high: "high", xhigh: null, max: "max"},
    compat: {allowEmptySignature: true},
  },
} }

pure invalid(detail: Str) -> Error {
  OverlayError.Invalid(f"Invalid Pi models overlay: {detail}")
}

pure fields(value: Any, label: Str) -> Result[Map[Any], Error] {
  if value is Map[Any] { Ok(value) } else { Err(invalid(f"{label} must be an object")) }
}

pure check_model(value: Any, pinned: Map[Any], provider: Str) -> Result[Unit, Error] {
  let model = fields(value, f"{provider} model")?
  for name in model.keys() {
    return Err(invalid(f"{provider} model field is not permitted: {name}")) when name != "name" and name not in pinned
  }
  let name = (model.get("name") ?? "").require(Str)?
  return Err(invalid(f"{provider} model name is required")) when name.trim() == ""
  for field in pinned.keys() {
    let same = field in model and json.encode(model[field])? == json.encode(pinned[field])?
    return Err(invalid(f"{provider} model {field} must match the pinned value")) when !same
  }
  Ok()
}

## Checks the authored template against the pinned overlays and prints it in its own key order.
export proc pi_models(template: Str, pins: data.Pins) -> Result[Str, Error] {
  let root = fields(json.decode(template)?, "template")?
  let schema = root.len() == 2 and "$schema" in root and "providers" in root and root["$schema"] == SCHEMA
  return Err(invalid("template must define only the Pi models schema and providers")) when !schema
  let providers = fields(root["providers"], "providers")?
  let expected = overlays()
  let known = [provider for provider in providers.keys() if provider in expected]
  return Err(invalid("provider set must match the pinned overlays")) when known.len() != providers.len() or known.len() != expected.len()
  for provider in expected.keys() {
    let pinned = fields(expected[provider], provider)?
    let id = pinned["id"].require(Str)?
    return Err(invalid(f"prohibited model {id}")) when data.banned(id, pins.bannedModels)
    let entry = fields(providers[provider], provider)?
    let models = (entry.get("models") ?? []).require(List[Any])?
    return Err(invalid(f"{provider} must list only its pinned model")) when entry.len() != 1 or models.len() != 1
    check_model(models[0], pinned, provider)
  }
  Ok(json_text.render(json_text.tokens(template)?, false)? + "\n")
}
