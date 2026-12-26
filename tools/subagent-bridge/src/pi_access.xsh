##! What Pi itself would use to reach a provider: the logins and model definitions in its directory.

use json_record as records
use policy_data as data

## Pi's own files name another credential or endpoint than the approved one, or cannot be read.
export error AccessError = Refused

const LOGINS = "auth.json"
const MODELS = "models.json"
# What Pi may be told about a provider without a change to where its requests go or who pays for them.
const HARMLESS = ["models"]

# A file that is missing defines nothing.
proc defined(file: Path) -> Result[Map[Any], Error] {
  match records.read(file) {
    Ok(value) => {
      guard let found = records.object(value) else { return Err(AccessError.Refused(f"Pi's {file.basename()} holds no object; admission refused")) }
      Ok(found)
    }
    Err(failure) => {
      return Ok({}) when failure is records.FileError.Missing
      Err(AccessError.Refused(f"Pi's {file.basename()} cannot be read or parsed; admission refused"))
    }
  }
}

pure member(value: Map[Any], name: Str) -> Map[Any] {
  records.object(records.field(value, name)) ?? {}
}

## Whether Pi has a login of its own for a provider.
export proc signed_in(directory: Path, provider: data.PiProvider) -> Bool {
  records.object(records.field(defined(directory / LOGINS) ?? {}, f"{provider}")) != null
}

## Refuses a provider for which Pi's files name another credential than KEY or another endpoint, because it could be metered.
export proc require_native(directory: Path, provider: data.PiProvider, key: Str) -> Result[Unit, Error] {
  let logins = defined(directory / LOGINS)?
  let login = f"{provider}" in logins and records.field(member(logins, f"{provider}"), "key") != key
  let own = member(member(defined(directory / MODELS)?, "providers"), f"{provider}")
  let moved = own.keys() |> any { |name| name not in HARMLESS }
  let models = records.field(own, "models").require(List[Any]) ?? []
  let sent_elsewhere = models |> any { |model| ["baseUrl", "headers"] |> any { |name| name in (records.object(model) ?? {}) } }
  if login or moved or sent_elsewhere {
    return Err(AccessError.Refused(f"Pi's own settings change the credential or endpoint of {provider}; admission refused"))
  }
  Ok()
}

pure openrouter_model() -> Map[Any] {
  let native = data.pins().nativePi
  {
    id: data.CHECKPOINT, name: "DeepSeek: DeepSeek V4.1 Flash 1214", api: "openai-completions", reasoning: true, input: ["text", "image"],
    contextWindow: 1048576, maxTokens: 943718, cost: {input: 0.035, output: 0.5, cacheRead: 0.035, cacheWrite: 0},
    thinkingLevelMap: native.openRouterThinkingLevelMap,
    compat: {
      thinkingFormat: "openrouter", supportsStrictMode: true, requiresReasoningContentOnAssistantMessages: true, openRouterRouting: native.openRouterRouting,
    },
  }
}

## Writes Pi's model definitions with the pinned OpenRouter model, whose routing forbids data retention, to a file of a worker's session.
export proc write_openrouter_models(directory: Path, session_directory: Path) -> Result[Path, Error] {
  var root = defined(directory / MODELS)?
  var providers = member(root, "providers")
  var provider = member(providers, f"{data.OpenRouterProvider}")
  let others = [model for model in records.field(provider, "models").require(List[Any]) ?? []
                if records.field(records.object(model) ?? {}, "id") != data.CHECKPOINT]
  provider["models"] = [@others, openrouter_model()]
  providers[f"{data.OpenRouterProvider}"] = provider
  root["providers"] = providers
  let file = session_directory / "openrouter-models.json"
  file.write(json.encode(root)?, mode: 0o600)?
  Ok(file)
}
