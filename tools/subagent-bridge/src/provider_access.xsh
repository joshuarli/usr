##! What a worker may use to reach its model provider: credentials, the OpenRouter admission gate, the contributor rule and its environment.
##! Every check fails closed. No key is logged, recorded or part of an error.

use json_record as records
use policy_data as data

## A provider that may not serve a worker now.
export error AccessError = Refused

## What OpenRouter's admission gate verified.
export type OpenRouterState = {zdrEndpoints: Int, limitRemainingUsd: Float, expiresAt: Str}

type KeyBudget = {remaining: Float, expires_at: Str}

## Where OpenRouter answers questions about its endpoints and keys.
export const OPENROUTER_URL = "https://openrouter.ai/api/v1"

## Why a worker without an OpenRouter key is refused.
export const OPENROUTER_MISSING_KEY = "OpenRouter credentials are not configured in this worker (vault OPENROUTER_API_KEY unavailable; run `vault set OPENROUTER_API_KEY`, then `vault unlock OPENROUTER_API_KEY --for 30m` or start the worker through `vault OPENROUTER_API_KEY --`); admission refused"

## Why a worker without a Token Pass key is refused.
export const TOKEN_PASS_MISSING_KEY = "Token Pass credentials unavailable: set the restricted VERCEL_TOKEN_PASS_API_KEY in vault or the environment"

const OPENROUTER_KEY = rx"^sk-or-v1-[A-Za-z0-9_-]+$"
const VISIBLE = rx"^[\x21-\x7E]+$"
const KEY_LIMIT = 4096
const REQUEST_TIMEOUT = 10s
const LARGEST_BUDGET = 1.0e300
const PARENT_ID = "USR_BRIDGE_PARENT_ID"
# A client started from a desktop has a short PATH, which these complete.
const TOOL_DIRECTORIES = ["/opt/homebrew/bin", "/opt/homebrew/opt/rustup/bin"]

proc variable(name: Str) -> Str {
  env.get_or(name, "") ?? ""
}

# What a command prints, or nothing when it fails; its standard error may quote a secret, so it is dropped.
proc printed(argv: List[Str], limit: Duration) -> Str {
  let ran = process.capture(process.command_argv(argv[0], argv, stdin: b"", timeout: limit)) ?? { |_| return "" }
  if ran.status.ok { (ran.stdout.utf8() ?? "").trim() } else { "" }
}

proc saved_key(name: Str, shape: Regex, limit: Duration) -> Str? {
  let current = variable(name)
  return current when shape.matches(current) and current.byte_len() < KEY_LIMIT
  let stored = printed(["vault", "get", name], limit)
  if shape.matches(stored) and stored.byte_len() < KEY_LIMIT { stored } else { null }
}

## Only vault may supply direct API credentials. An inherited Codex login or key has no authority here.
export proc direct_key() -> Str? {
  let ran = process.capture(process.command_argv("vault", ["vault", "get", "CODEX_API_KEY"],
    env: direct_environment() ?? { |_| return null }, env_clear: true, stdin: b"", timeout: 5s)) ?? { |_| return null }
  return null when !ran.status.ok
  let key = (ran.stdout.utf8() ?? "").trim()
  if key.byte_len() <= KEY_LIMIT and rx"^sk-[A-Za-z0-9_-]+$".matches(key) and key != "sk-pi-codex-api-placeholder" { key } else { null }
}

## Start the direct host without inherited credentials, provider configuration or preload hooks.
export proc direct_environment() -> Result[Map[Bytes], Error] {
  let allowed = ["HOME", "PATH", "TMPDIR", "XDG_CACHE_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_RUNTIME_DIR", "XDG_STATE_HOME", "SYNC_XSH_CACHE", "USR_SCOPED_WORKER"]
  Ok({name: value for {key: name, value} in worker_environment()? if name in allowed})
}

## The OpenRouter key from the environment or the vault.
export proc openrouter_key() -> Str? {
  saved_key("OPENROUTER_API_KEY", OPENROUTER_KEY, 15s)
}

## The dedicated Token Pass key. A general gateway key or a saved gateway login does not count, because it could be metered.
export proc token_pass_key() -> Str? {
  saved_key("VERCEL_TOKEN_PASS_API_KEY", VISIBLE, 2s)
}

## The OpenCode key from the environment, or the active login of the OpenCode command.
export proc opencode_key() -> Str? {
  let current = variable("OPENCODE_API_KEY")
  return current when current.trim() != ""
  let logins = (json.decode(printed(["opencode", "auth", "export"], 10s)) ?? null).require(List[Any]) ?? []
  for login in logins {
    let found = records.object(login) ?? {}
    let value = records.object(records.field(found, "value")) ?? {}
    if records.field(found, "active") == true and records.field(found, "integrationID") == "opencode" and records.field(value, "type") == "oauth" {
      guard let access = records.text(value, "access") else { return null }
      return if !access.is_empty() and access.byte_len() < KEY_LIMIT { access } else { null }
    }
  }
  null
}

## How many endpoints with zero data retention and no safety retention serve the pinned model.
export pure zdr_endpoints(payload: Any) -> Result[Int, Error] {
  let malformed = AccessError.Refused("OpenRouter ZDR inventory response is malformed; admission refused")
  let listed = records.field(records.object(payload) ?? {}, "data").require(List[Any]) ?? { |_| return Err(malformed) }
  var eligible = 0
  for entry in listed {
    let endpoint = records.object(entry) ?? {}
    let model = records.text(endpoint, "model_id")
    return Err(malformed) when model == null
    if model == data.OPENROUTER_TIER_MODELS["scout"].id and records.field(endpoint, "safety_retention") == false { eligible += 1 }
  }
  Ok(eligible)
}

pure amount(value: Any) -> Float? {
  return (value.require(Int) ?? 0).float() when value is Int
  value.require(Float) ?? null
}

# The remaining budget and expiry of a key that may run inference at the given time.
proc key_budget(payload: Any, now: Int) -> Result[KeyBudget, Error] {
  guard let key = records.object(records.field(records.object(payload) ?? {}, "data")) else {
    return Err(AccessError.Refused("OpenRouter key metadata response is malformed; admission refused"))
  }
  if records.field(key, "is_management_key") == true or records.field(key, "is_provisioning_key") == true {
    return Err(AccessError.Refused("OpenRouter management/provisioning keys cannot run inference lanes; admission refused"))
  }
  let expires_at = records.text(key, "expires_at") ?? ""
  if (records.epoch_ms(expires_at) ?? 0) <= now {
    return Err(AccessError.Refused("OpenRouter key is expired or carries no expiry; admission refused"))
  }
  let budget = records.object(records.field(key, "effective_budget")) ?? {}
  let remaining = amount(records.field(budget, "remaining_usd")) ?? amount(records.field(key, "limit_remaining")) ?? 0.0
  if remaining > 0.0 and remaining < LARGEST_BUDGET { return Ok(KeyBudget(remaining:, expires_at:)) }
  Err(AccessError.Refused("OpenRouter key has no verified remaining budget; paid admission refused"))
}

# No redirect is followed, so the key reaches only the host it was meant for.
proc fetched(what: Str, url: Str, key: Str?) -> Result[Any, Error] {
  let headers = if key == null { [] } else { [{name: "Authorization", value: f"Bearer {key}"}] }
  let answer = net.request({method: "GET", url, headers, timeout: REQUEST_TIMEOUT, redirects: 0, redirect_limit: "return"})?
  if answer.status < 200 or answer.status > 299 {
    return Err(AccessError.Refused(f"OpenRouter {what} request failed (HTTP {answer.status}); admission refused"))
  }
  json.decode(answer.body as Str)
}

## Admits an OpenRouter worker only when an endpoint without data retention serves the pinned model and the key has budget left.
export proc openrouter_preflight(key: Str?, url = OPENROUTER_URL) -> Result[OpenRouterState, Error] {
  return Err(AccessError.Refused(OPENROUTER_MISSING_KEY)) when key == null
  let zdr = zdr_endpoints(fetched("ZDR inventory", f"{url}/endpoints/zdr", null)?)?
  if zdr < 1 {
    let model = data.OPENROUTER_TIER_MODELS["scout"].id
    return Err(AccessError.Refused(f"No ZDR endpoint with Safety Retention disabled serves {model}; admission refused"))
  }
  let budget = key_budget(fetched("key metadata", f"{url}/auth/key", key)?, time.now())?
  Ok(OpenRouterState(zdr, budget.remaining, budget.expires_at))
}

## Whether a model's provider may train on what it is sent.
export pure contributor_model(model: Str) -> Bool {
  "contributor" in model.lower()
}

## Whether a worker in this directory may use such a model. The repository's primary checkout can forbid it, and so can USR_CONTRIBUTOR_MODE=deny.
export proc contributor_allowed(worker_directory: Path) -> Bool {
  return false when (env.get_or("USR_CONTRIBUTOR_MODE", "") ?? "deny") == "deny"
  let common = printed(["git", "-C", worker_directory.display(), "rev-parse", "--path-format=absolute", "--git-common-dir"], 2s)
  return false when !common.ends_with("/.git")
  match fs.stat(fp"{common}".parent() / ".agents/no-contributor", follow_symlinks: true) {
    Ok(_) => false
    Err(failure) => failure is NotFound
  }
}

proc tool_path() -> Str {
  var parts = [part for part in variable("PATH").split(":") if part != ""]
  for each in [f"{variable("HOME")}/.local/bin", @TOOL_DIRECTORIES] {
    if each not in parts { parts += [each] }
  }
  parts.join(":")
}

## The caller's environment without the module path of the bridge's own XSH programs, which a worker must not inherit.
export proc base_environment() -> Result[Map[Bytes], Error] {
  var variables: Map[Bytes] = {}
  for entry in env.entries()? {
    let name = entry.name.utf8() ?? ""
    if name not in ["", "XSH_MODULE_PATH"] { variables[name] = entry.value }
  }
  Ok(variables)
}

## The environment of a worker process, without the authority of the coordinator that starts it.
export proc worker_environment() -> Result[Map[Bytes], Error] {
  var variables = {name: value for {key: name, value} in base_environment()? if name != PARENT_ID}
  variables["USR_SCOPED_WORKER"] = b"1"
  variables["PATH"] = bytes.from_text(tool_path())
  Ok(variables)
}

## Whether the Codex command is signed in with a ChatGPT account; API keys do not count.
export proc codex_signed_in() -> Bool {
  let variables = worker_environment() ?? { |_| return false }
  let signed_in = {name: value for {key: name, value} in variables if name not in ["OPENAI_API_KEY", "CODEX_API_KEY"]}
  let ran = process.capture(process.command_argv("codex", ["codex", "login", "status"], env: signed_in, env_clear: true, stdin: b"", timeout: 5s)) ?? { |_| return false }
  ran.status.ok and "Logged in using ChatGPT" in ran.stdout.decode_lossy() + ran.stderr.decode_lossy()
}
