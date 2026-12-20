use xsh_test

type Pin = {providerID: Str, id: Str, variant: Str}
type Native = {goModels: Map[Pin], delegation: Map[List[Str]], openRouterModels: Map[Pin], openRouterAgentNames: Map[Str],
               openRouterDelegation: Map[List[Str]], tokenPassModels: Map[Pin], tokenPassAgentNames: Map[Str],
               tokenPassDelegation: Map[List[Str]], tools: Map[List[Str]], maxSubagentDepth: Int, modelAllowlist: List[Str]}
type Policy = {nativePi: Native, harnesses: Map[Bool]}
type ScopeAgent = {allow: List[Str]}
type ModelScope = {enforce: Bool, strict: Bool, allow: List[Str], agents: Map[ScopeAgent]}
type Subagents = {maxThinking: Str, modelScope: ModelScope, agentOverrides: Map[Map[Str]]}
type Settings = {lastChangelogVersion: Str, defaultProvider: Str, defaultModel: Str, defaultThinkingLevel: Str,
                 packages: List[Str], skills: List[Str], subagents: Subagents}
type DepthConfig = {maxSubagentDepth: Int}
type RuntimePin = {version: Str}
type Profile = {name: Str, pin: Pin, children: List[Str], tools: List[Str]}
type Fields = {scalars: Map[Str], lists: Map[List[Str]]}

let source = p".".resolve()?
let profile = fp"{source}/dotfiles/base/.pi/agent"
let name_characters = "abcdefghijklmnopqrstuvwxyz0123456789-"

pure model_of(pin: Pin) -> Str {
  pin.providerID + "/" + pin.id
}

pure valid_name(name: Str) -> Bool {
  if name.is_empty() { return false }
  for index in range(name.count_chars()) {
    if name[index..index + 1] not in name_characters { return false }
  }
  true
}

proc parse_blocks(text: Str) -> Result[Map[List[Str]], Error] {
  var blocks: Map[List[Str]] = {}
  var active = ""
  var body: List[Str] = []
  for line in text.lines() {
    if "# policy:" not in line { 
      if active != "" { body += [line] }
      continue
    }
    var kind = ""
    var name = ""
    if line.starts_with("# policy:begin ") {
      kind = "begin"
      name = line["# policy:begin ".byte_len()..line.byte_len()]
    } else if line.starts_with("# policy:end ") {
      kind = "end"
      name = line["# policy:end ".byte_len()..line.byte_len()]
    }
    if kind == "" or !valid_name(name) {
      return Err(xsh_test.TestError.Failed("malformed generated policy marker"))
    }
    if kind == "begin" {
      if active != "" or name in blocks { return Err(xsh_test.TestError.Failed("duplicate or nested generated policy block: " + name)) }
      active = name
      body = []
    } else {
      if active != name { return Err(xsh_test.TestError.Failed("unmatched generated policy block: " + name)) }
      blocks[name] = body
      active = ""
    }
  }
  if active != "" { return Err(xsh_test.TestError.Failed("unclosed generated policy block: " + active)) }
  Ok(blocks)
}

proc yaml_fields(block: List[Str]) -> Result[Fields, Error] {
  var scalars: Map[Str] = {}
  var lists: Map[List[Str]] = {}
  var current = ""
  for line in block {
    if line.trim().is_empty() or line.starts_with("# Generated") { continue }
    if line.starts_with("  - ") {
      if current == "" { return Err(xsh_test.TestError.Failed("generated YAML list item without a key")) }
      lists[current] = lists.get(current)? + [line["  - ".byte_len()..line.byte_len()].trim()]
      continue
    }
    if line.starts_with(" ") { return Err(xsh_test.TestError.Failed("unexpected generated YAML indentation: " + line)) }
    let parts = line.split(":")
    if parts.len() < 2 { return Err(xsh_test.TestError.Failed("malformed generated YAML line: " + line)) }
    let key = parts[0].trim()
    let value = line[parts[0].byte_len() + 1..line.byte_len()].trim()
    if value.is_empty() {
      current = key
      lists[key] = []
    } else {
      scalars[key] = value
      current = ""
    }
  }
  Ok(Fields(scalars: scalars, lists: lists))
}

proc product(term: Str) -> Result[Int, Error] {
  var total = 1
  for factor in term.split("*") {
    guard let value = factor.trim().parse_int() else { return Err(xsh_test.TestError.Failed("unsupported arithmetic in Pi deadline constant")) }
    total = total * value
  }
  Ok(total)
}

proc pi_run_deadline() -> Result[Int, Error] {
  let text = fp"{source}/tools/subagent-bridge/src/tier-policy.ts".read_text()?
  for line in text.lines() {
    if "PI_RUN_DEADLINE_MS:" in line and ": number" in line and "=" in line {
      let expression = line.split("=")[1].trim()
      var total = 0
      for term in expression.split("+") {
        total += product(term)?
      }
      return Ok(total)
    }
  }
  Err(xsh_test.TestError.Failed("missing PI_RUN_DEADLINE_MS"))
}

proc expected_profiles(native: Native) -> Result[List[Profile], Error] {
  var profiles: List[Profile] = []
  for {key: tier, value: pin} in native.goModels {
    profiles += [Profile(name: tier, pin: pin, children: native.delegation.get(tier)?, tools: native.tools.get(tier)?)]
  }
  for {key: tier, value: pin} in native.openRouterModels {
    profiles += [Profile(name: native.openRouterAgentNames.get(tier)?, pin: pin, children: native.openRouterDelegation.get(tier)?, tools: native.tools.get(tier)?)]
  }
  for {key: tier, value: pin} in native.tokenPassModels {
    profiles += [Profile(name: native.tokenPassAgentNames.get(tier)?, pin: pin, children: native.tokenPassDelegation.get(tier)?, tools: native.tools.get(tier)?)]
  }
  Ok(profiles)
}

proc same_set(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  for item in got {
    xsh_test.expect(item in want, f"{label}: unexpected {item}")?
  }
  for item in want {
    xsh_test.expect(item in got, f"{label}: missing {item}")?
  }
  Ok()
}

proc agree(policy: Policy) -> Result[Unit, Error] {
  let native = policy.nativePi
  let settings = json.decode(fp"{profile}/settings.json".read_text()?)?.require(Settings)?
  let worker_pin = native.goModels.get("worker")?
  xsh_test.same("provider", settings.defaultProvider, worker_pin.providerID)?
  xsh_test.same("model", settings.defaultModel, worker_pin.id)?
  xsh_test.same("thinking", settings.defaultThinkingLevel, worker_pin.variant)?
  xsh_test.expect(settings.packages == [], "packages must be empty")?
  xsh_test.expect(settings.skills == ["~/.agents/skills"], "skills must be the global skills directory")?
  let sub = settings.subagents
  xsh_test.same("max thinking", sub.maxThinking, "max")?
  let depth = json.decode(fp"{profile}/extensions/subagent/config.json".read_text()?)?.require(DepthConfig)?
  xsh_test.same_int("depth", depth.maxSubagentDepth, native.maxSubagentDepth)?
  xsh_test.expect(sub.modelScope.enforce, "model scope is not enforced")?
  xsh_test.expect(sub.modelScope.strict, "model scope is not strict")?
  xsh_test.expect(sub.modelScope.allow == native.modelAllowlist, "model scope allow differs from the policy allowlist")?
  for model in native.modelAllowlist {
    xsh_test.same_int(f"allowlist {model}", [other for other in native.modelAllowlist if other == model].len(), 1)?
  }
  let approved = [model_of(pin) for {value: pin} in native.goModels] + [model_of(pin) for {value: pin} in native.openRouterModels] + [model_of(pin) for {value: pin} in native.tokenPassModels]
  same_set("allowlist", native.modelAllowlist, approved)?
  let expected = expected_profiles(native)?
  let names = [entry.name for entry in expected]
  same_set("agent overrides", [key for {key} in sub.agentOverrides], names)?
  same_set("model scope agents", [key for {key} in sub.modelScope.agents], names)?
  let deadline = pi_run_deadline()?
  for entry in expected {
    let model = model_of(entry.pin)
    let want: Map[Str] = {model: model, thinking: entry.pin.variant}
    xsh_test.expect(sub.agentOverrides.get(entry.name)? == want, f"{entry.name}: agent override differs")?
    xsh_test.expect(sub.modelScope.agents.get(entry.name)?.allow == [model], f"{entry.name}: model scope differs")?
    let agent = fp"{profile}/agents/{entry.name}.md".read_text()?
    xsh_test.expect(f"name: {entry.name}" in agent.lines(), f"{entry.name}: missing name line")?
    let blocks = parse_blocks(agent)?
    xsh_test.expect([key for {key} in blocks] == ["native-profile"], f"{entry.name}: unexpected blocks")?
    let fields = yaml_fields(blocks.get("native-profile")?)?
    let scalars: Map[Str] = {model: model, thinking: entry.pin.variant, allowNestedSubagents: "true",
                             maxSubagentDepth: f"{native.maxSubagentDepth}", timeoutMs: f"{deadline}"}
    let lists: Map[List[Str]] = {tools: entry.tools, allowedAgents: entry.children}
    xsh_test.expect(fields.scalars == scalars, f"{entry.name}: scalar profile fields differ: {json.encode(fields.scalars)?}")?
    xsh_test.expect(fields.lists == lists, f"{entry.name}: list profile fields differ: {json.encode(fields.lists)?}")?
    xsh_test.expect("god" not in fields.lists.get("allowedAgents")?, f"{entry.name}: delegates to god")?
  }
  xsh_test.expect(!fp"{profile}/agents/muse-worker.md".exists()?, "Muse worker profile is retired")?
  let model_settings = json.decode(fp"{profile}/models.json".read_text()?)?.require(Map[Any])?
  let model_providers = model_settings.get("providers")?.require(Map[Any])?
  xsh_test.same_int("Pi models provider count", model_providers.len(), 2)?
  xsh_test.expect("opencode-go" in model_providers and "vercel-ai-gateway" in model_providers, "Pi models providers must overlay only opencode-go and vercel-ai-gateway")?
  let model_provider = model_providers.get("opencode-go")?.require(Map[Any])?
  xsh_test.same_int("Pi models provider field count", model_provider.len(), 1)?
  xsh_test.expect("models" in model_provider, "Pi models provider may only list models")?
  let model_entries = model_provider.get("models")?.require(List[Any])?
  xsh_test.same_int("Pi models entries", model_entries.len(), 1)?
  let model_entry = model_entries[0].require(Map[Any])?
  xsh_test.same_int("Pi overlay model field count", model_entry.len(), 10)?
  xsh_test.expect("id" in model_entry and "name" in model_entry and "api" in model_entry and "baseUrl" in model_entry, "Pi overlay model fields differ")?
  xsh_test.expect("reasoning" in model_entry and "input" in model_entry and "cost" in model_entry and "contextWindow" in model_entry, "Pi overlay model fields differ")?
  xsh_test.expect("maxTokens" in model_entry and "thinkingLevelMap" in model_entry, "Pi overlay model fields differ")?
  xsh_test.same("Pi overlay model", model_entry.get("id")?.require(Str)?, "muse-ember-1.1")?
  xsh_test.same("Pi overlay api", model_entry.get("api")?.require(Str)?, "openai-responses")?
  xsh_test.same("Pi overlay base URL", model_entry.get("baseUrl")?.require(Str)?, "https://opencode.ai/inference/go/openai/v1")?
  xsh_test.same_int("Pi overlay context", model_entry.get("contextWindow")?.require(Int)?, 1048576)?
  xsh_test.same_int("Pi overlay max tokens", model_entry.get("maxTokens")?.require(Int)?, 270000)?
  let model_cost = model_entry.get("cost")?.require(Map[Any])?
  xsh_test.same_int("Pi overlay cost field count", model_cost.len(), 4)?
  xsh_test.expect("input" in model_cost and "output" in model_cost and "cacheRead" in model_cost and "cacheWrite" in model_cost, "Pi overlay cost fields differ")?
  let gateway_provider = model_providers.get("vercel-ai-gateway")?.require(Map[Any])?
  xsh_test.same_int("Pi gateway provider field count", gateway_provider.len(), 1)?
  xsh_test.expect("models" in gateway_provider, "Pi gateway provider may only list models")?
  let gateway_entries = gateway_provider.get("models")?.require(List[Any])?
  xsh_test.same_int("Pi gateway entries", gateway_entries.len(), 1)?
  let gateway_entry = gateway_entries[0].require(Map[Any])?
  xsh_test.same_int("Pi gateway entry field count", gateway_entry.len(), 10)?
  xsh_test.expect("baseUrl" not in gateway_entry, "Pi gateway overlay must inherit the built-in endpoint")?
  xsh_test.same("Pi gateway overlay model", gateway_entry.get("id")?.require(Str)?, "deepseek/deepseek-v4.1-flash-1214")?
  xsh_test.same("Pi gateway overlay api", gateway_entry.get("api")?.require(Str)?, "anthropic-messages")?
  xsh_test.same_int("Pi gateway context", gateway_entry.get("contextWindow")?.require(Int)?, 1048576)?
  xsh_test.same_int("Pi gateway max tokens", gateway_entry.get("maxTokens")?.require(Int)?, 262144)?
  let gateway_cost = gateway_entry.get("cost")?.require(Map[Any])?
  xsh_test.same_int("Pi gateway cost field count", gateway_cost.len(), 4)?
  xsh_test.expect("input" in gateway_cost and "output" in gateway_cost and "cacheRead" in gateway_cost and "cacheWrite" in gateway_cost, "Pi gateway cost fields differ")?
  xsh_test.expect(gateway_entry.get("compat")?.require(Map[Any])?.get("allowEmptySignature")?.require(Bool)?, "Pi gateway compat must allow empty signatures")?
  xsh_test.expect("god" not in [key for {key} in sub.agentOverrides], "god has an override")?
  xsh_test.expect(!fp"{profile}/agents/god.md".exists()?, "god profile exists")?
  xsh_test.expect(!fp"{profile}/AGENTS.md".is_symlink()?, "AGENTS.md is a symlink")?
  let contract = fp"{profile}/AGENTS.md".read_text()?
  let orchestration = fp"{source}/dotfiles/base/.agents/skills/orchestrate/SKILL.md".read_text()?
  if policy.harnesses.get("subagent-bridge")? {
    xsh_test.has("contract", contract, "`subagent-bridge` by default")?
    xsh_test.has("orchestration", orchestration, "`worker_model_check`")?
  } else {
    xsh_test.has("contract", contract, "native subagents directly")?
    xsh_test.has("contract", contract, "Pi's native subagent tool and enabled named tier profiles")?
    xsh_test.has("contract", contract, "without bridge probes, fallback or lane registration")?
    xsh_test.lacks("contract", contract, "`subagent-bridge` by default")?
    xsh_test.has("orchestration", orchestration, "Pi's native subagent tool")?
    xsh_test.lacks("orchestration", orchestration, "`worker_model_check`")?
  }
  xsh_test.has("pi docs", fp"{source}/docs/pi.md".read_text()?, "opencode auth export")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "last-changelog-seed-matches-runtime-pin" => {
      let settings = json.decode(fp"{profile}/settings.json".read_text()?)?.require(Settings)?
      let pin = json.decode(fp"{source}/tools/pi/runtime.pin.json".read_text()?)?.require(RuntimePin)?
      xsh_test.same("changelog version", settings.lastChangelogVersion, pin.version)
    }
    "profile-and-orchestration-agree" => {
      agree(json.decode(fp"{source}/tools/policy/policy.generated.json".read_text()?)?.require(Policy)?)
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "last-changelog-seed-matches-runtime-pin", "profile-and-orchestration-agree",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
