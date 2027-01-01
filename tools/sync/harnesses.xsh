##! Read the repository's harness switchboard and check Pi and Devin launches without probing clients.

## The harnesses harnesses.json switches, without the bridge and the Devin free tier.
export const HARNESS_IDS = ["antigravity", "claude", "codex", "copilot", "deepseek", "devin", "fx", "grok", "muse", "opencode",
                            "opencode-go", "pi", "xfx"]
## The member of harnesses.json that ranks the bridge routes; the model policy reads and validates it.
export const ROUTE_ORDER = "bridge-route-order"
## The shared Pi subagent bridge switch; it does not disable any native harness.
export const BRIDGE_ID = "subagent-bridge"
## Every switch harnesses.json must name, and nothing else.
export const SWITCH_IDS = ["antigravity", "claude", "codex", "codex-bridge-worker", "copilot", "deepseek", "devin", "devin-free", "fx", "fx-worker",
                           "grok", "muse", "opencode", "opencode-go", "openrouter", "pi", "pi-codex-api", "subagent-bridge", "vercel-token-pass", "xfx", "xfx-subscription", "xfx-worker"]
## The command names harness-enabled accepts beside the switch IDs, each with the switch it means.
export const CLI_HARNESSES = [["claude", "claude"], ["codex", "codex"], ["pi", "pi"], ["opencode", "opencode"],
                              ["devin", "devin"], ["agy", "antigravity"], ["antigravity", "antigravity"], ["copilot", "copilot"],
                              ["fx", "fx"], ["grok", "grok"], ["muse", "muse"], ["dsh", "deepseek"], ["xfx", "xfx"]]

## The switch a command name means, or the name itself when it already is a switch ID.
export pure canonical(name: Str) -> Str {
  for pair in CLI_HARNESSES {
    if pair[0] == name { return pair[1] }
  }
  name
}

const PI_PROVIDERS = ["opencode-go", "devin", "openrouter"]
const PI_MAINTENANCE_COMMANDS = ["auth", "install", "remove", "update", "list", "config", "mcp"]
const PI_MAINTENANCE_FLAGS = ["--help", "-h", "--version", "-v", "--list-models"]
const PI_NO_EXTENSIONS = ["--no-extensions", "-ne"]
const PI_VALUE_OPTIONS = ["--provider", "--model", "--api-key", "--system-prompt", "--append-system-prompt", "--name", "-n", "--session",
                          "--session-id", "--fork", "--session-dir", "--models", "--tools", "-t", "--exclude-tools", "-xt", "--thinking",
                          "--export", "--extension", "-e", "--skill", "--prompt-template", "--theme"]

## The model the Devin free tier runs.
export const DEVIN_FREE_MODEL = "swe-2-1-max"
## The native model family Devin selects outside the free tier; its catalog chooses the pairing.
export const DEVIN_FUSION_MODEL = "fusion"
const DEVIN_MAINTENANCE_COMMANDS = ["auth", "models", "doctor", "rules", "skills", "plugins", "mcp", "completion", "help", "update", "version",
                                    "list", "rm", "ssh", "forward", "sandbox", "setup", "uninstall", "migrate", "daemon"]
const DEVIN_MAINTENANCE_FLAGS = ["--help", "-h", "--version", "-V"]
const DEVIN_VALUE_OPTIONS = ["--model", "--config", "--refusal-fallback", "--prompt-file", "--permission-mode", "--process-model", "--verbosity",
                             "--agent-type"]
const DEVIN_OPTIONAL_VALUE_OPTIONS = ["--print", "-p", "--resume", "-r", "--export", "--respect-workspace-trust"]
const CLOUD_ERROR = "cloud sessions do not use the local free-model settings"

## Read harnesses.json under root, refusing anything but the exact set of switches with boolean values.
export proc read_switches(root: Path) -> Result[Map[Bool], Error] {
  let location = fp"{root}/harnesses.json"
  let text = location.read_text()?
  let value = json.decode(text) ?? { |failure| fail f"{location}: {failure.message}" }
  let object = value.require(Map[Any]) ?? { |failure| fail f"{location}: expected exactly the supported harness and bridge switches" }
  if [key for key in object.keys() if key != ROUTE_ORDER] != SWITCH_IDS { fail f"{location}: expected exactly the supported harness and bridge switches" }
  var switches: Map[Bool] = {}
  for {key, value: item} in object {
    continue when key == ROUTE_ORDER
    let enabled = item.require(Bool) ?? { |failure| fail f"{location}: harness switches must be booleans" }
    switches[key] = enabled
  }
  Ok(switches)
}

## Whether the shared Pi subagent bridge is enabled.
export pure bridge_enabled(switches: Map[Bool]) -> Bool {
  switches.get(BRIDGE_ID) ?? false
}

## Whether the named switch is on.
export pure enabled(switches: Map[Bool], key: Str) -> Bool {
  switches.get(key) ?? false
}

## Why a Devin launch is blocked while the free tier is on, or null; the arguments are never rewritten.
export proc devin_launch_error(argv: List[Str], switches: Map[Bool]) -> Str? {
  if !enabled(switches, "devin-free") { return null }
  var failure: Str? = null
  var maintenance = false
  var command_seen = false
  var index = 0
  while index < argv.len() {
    let arg = argv[index]
    if arg == "--" { break }
    let split = arg.split("=", 1)
    let option = split[0]
    let separated = split.len() > 1
    var value = if separated { split[1] } else { "" }
    if option in DEVIN_VALUE_OPTIONS and !separated and index + 1 < argv.len() and argv[index + 1] != "--" {
      index += 1
      value = argv[index]
    } else if option in DEVIN_OPTIONAL_VALUE_OPTIONS and !separated and index + 1 < argv.len() and !argv[index + 1].starts_with("-") {
      index += 1
    }
    if arg in DEVIN_MAINTENANCE_FLAGS {
      maintenance = true
    } else if option == "--model" and value != DEVIN_FREE_MODEL {
      failure = f"--model must be {DEVIN_FREE_MODEL}"
    } else if option == "--refusal-fallback" and any_other_model(value) {
      failure = f"--refusal-fallback may only name {DEVIN_FREE_MODEL}"
    } else if option == "--config" {
      failure = "--config would replace the managed free-model and subagent settings"
    } else if option == "--cloud" {
      failure = CLOUD_ERROR
    } else if !arg.starts_with("-") and !command_seen {
      command_seen = true
      maintenance = maintenance or arg in DEVIN_MAINTENANCE_COMMANDS
      if arg == "cloud" { failure = CLOUD_ERROR }
    }
    index += 1
  }
  if maintenance { return null }
  if let reason = failure {
    return f"Devin free mode: {reason}; run make toggle-devin-free to use native Fusion or other models"
  }
  null
}

pure present(value: Str?) -> Bool {
  if let text = value { text != "" } else { false }
}

pure any_other_model(value: Str) -> Bool {
  for model in value.split(",") {
    if model.trim() != "" and model.trim() != DEVIN_FREE_MODEL { return true }
  }
  false
}

proc pi_settings(root: Path) -> Result[Map[Any], Error] {
  let home = env.get("HOME") ?? ""
  let given = env.get("PI_CODING_AGENT_DIR") ?? ""
  let chosen = if given == "" { f"{home}/.pi/agent" } else { given }
  let agent_dir = if chosen == "~" { home } else if chosen.starts_with("~/") { f"{home}/{chosen.byte_slice(2)}" } else { chosen }
  var settings: Map[Any] = {}
  for location in [fp"{root}/dotfiles/base/.pi/agent/settings.json", fp"{agent_dir}/settings.json", fp"{fs.cwd()?}/.pi/settings.json"] {
    let present = match fs.stat(location, follow_symlinks: true) {
      Ok(stat) => stat.kind == "file"
      Err(_) => false
    }
    if !present { continue }
    var text = location.read_text()?
    if text.starts_with("\u{feff}") { text = text.byte_slice(3) }
    let decoded = json.decode(text) ?? { |failure| fail f"{location}: {failure.message}" }
    let object = decoded.require(Map[Any]) ?? { |failure| fail f"{location}: expected Pi settings object" }
    for {key, value} in object { settings[key] = value }
  }
  Ok(settings)
}

## Why a Pi launch is blocked while a subscription provider is disabled, or null; it checks known choices and never rewrites arguments.
export proc pi_launch_error(root: Path, argv: List[Str], switches: Map[Bool]) -> Result[Str?, Error] {
  if argv.len() > 0 and argv[0] in PI_MAINTENANCE_COMMANDS { return Ok(null) }
  var provider: Str? = null
  var model: Str? = null
  var maintenance = false
  var no_extensions = false
  var index = 0
  while index < argv.len() {
    let arg = argv[index]
    if arg == "--" { break }
    if arg in PI_MAINTENANCE_FLAGS { maintenance = true }
    if arg in PI_NO_EXTENSIONS { no_extensions = true }
    if arg in PI_VALUE_OPTIONS and index + 1 < argv.len() {
      index += 1
      if arg == "--provider" {
        provider = argv[index].lower()
      } else if arg == "--model" {
        model = argv[index]
      } else if arg == "--export" {
        maintenance = true
      }
    }
    index += 1
  }
  if maintenance { return Ok(null) }
  let disabled = [name for name in PI_PROVIDERS if name == "devin" or !enabled(switches, name)]
  if disabled.is_empty() { return Ok(null) }
  let switchboard = fp"{root}/harnesses.json"
  if no_extensions {
    return Ok("Pi provider switches require its provider-switches extension; remove --no-extensions/-ne")
  }
  var model_provider: Str? = null
  if let chosen = model {
    if "/" in chosen { model_provider = chosen.split("/", 1)[0].lower() }
  }
  for selected in [provider, model_provider] {
    if let name = selected {
      if name in disabled {
        return Ok(f"Pi provider '{name}' is disabled in {switchboard}; choose an enabled --provider with --model")
      }
    }
  }
  if present(model) and (present(provider) or present(model_provider)) { return Ok(null) }
  let settings = pi_settings(root)?
  let current = settings.get("defaultProvider") ?? null
  var default_provider: Str? = null
  if current != null {
    default_provider = current.require(Str) ?? { |failure| fail "Pi defaultProvider must be a string" }
  }
  if let name = default_provider {
    if name in disabled {
      return Ok(f"Pi default provider '{name}' is disabled in {switchboard}; choose an enabled --provider with --model (no automatic model substitution)")
    }
  }
  if let chosen = model {
    if chosen != "" {
      return Ok("Pi cannot preflight an unqualified --model while a provider is disabled; choose an enabled --provider with --model")
    }
  }
  Ok(null)
}
