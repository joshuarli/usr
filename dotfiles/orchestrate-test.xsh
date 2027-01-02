use xsh_test

type Blocks = {names: List[Str], bodies: Map[Str]}
type Table = {rows: List[Map[Str]]}
type Fields = {scalars: Map[Str], lists: Map[List[Str]]}
type Route = {executor: Str, provider: Str, model: Str, effort: Str}
type Segment = {label: Str, model: Str, effort: Str}
type Pin = {name: Str, model: Str, effort: Str, selector: Str, has_effort: Bool}
type Label = {harness: Str, label: Str}
type Fixture = {text: Str, skill: Blocks, pins: Blocks}
type PinGroup = {directory: Str, extension: Str, pins: Map[Pin]}
type Expectation = {path: Str, names: List[Str]}

let root = p".".resolve()?
let policy = json.decode(fp"{root}/tools/policy/policy.generated.json".read_text()?)?
let tiers = json.get(policy, ["tiers"], []).require(List[Str])?
let harness = json.get(policy, ["harnesses"], {}).require(Map[Bool])?
let banned = json.get(policy, ["bannedModels"], []).require(List[Str])?
let bridge = harness["subagent-bridge"]
# A bridge route needs an enabled route switch; with fx, fx-worker, codex, codex-bridge-worker, pi and the XFX switches off, none is admitted.
let routed = bridge and ((harness["fx"] and harness["fx-worker"]) or (harness["xfx"] and harness["xfx-worker"]) or (harness["codex"] and harness["codex-bridge-worker"]) or (harness["pi"] and harness["opencode-go"]))
let contract_paths = ["dotfiles/base/.agents/instructions/normal.claude.md", "dotfiles/base/.agents/instructions/lean.claude.md",
                      "dotfiles/base/.agents/instructions/AGENTS.md", "dotfiles/base/.agents/instructions/lean.md"]
let global_paths = ["dotfiles/base/.agents/instructions/AGENTS.md", "dotfiles/base/.agents/instructions/lean.md"]
let skill_path = "dotfiles/base/.agents/skills/orchestrate/SKILL.md"
let pins_path = "dotfiles/base/.agents/skills/orchestrate/references/pins.md"
let readme_path = "tools/subagent-bridge/README.md"

pure native_labels() -> List[Label] {
  [Label(harness: "opencode", label: "OpenCode"), Label(harness: "devin", label: "Devin"),
   Label(harness: "antigravity", label: "Antigravity"),
   Label(harness: "copilot", label: "Copilot CLI"), Label(harness: "muse", label: "Muse")]
}

pure native_contract(name: Str) -> Str {
  match name {
    "opencode" => "dotfiles/base/.config/opencode/AGENTS.md"
    "devin" => "dotfiles/base/.config/devin/AGENTS.md"
    "antigravity" => "dotfiles/base/.gemini/config/AGENTS.md"
    "copilot" => "dotfiles/base/.copilot/copilot-instructions.md"
    else => "dotfiles/base/.config/muse/AGENTS.md"
  }
}

proc read(relative: Str) -> Result[Str, Error] {
  Ok(fp"{root}/{relative}".read_text()?)
}

proc refuse_blocks(detail: Str) -> Result[Blocks, Error] {
  Err(xsh_test.TestError.Failed(detail))
}

proc refuse_table(detail: Str) -> Result[Table, Error] {
  Err(xsh_test.TestError.Failed(detail))
}

proc refuse_fields(detail: Str) -> Result[Fields, Error] {
  Err(xsh_test.TestError.Failed(detail))
}

proc pstr(value: Any, keys: List[Any]) -> Result[Str, Error] {
  Ok(json.get(value, keys)?.require(Str)?)
}

proc pmap(value: Any, keys: List[Any]) -> Result[Map[Any], Error] {
  Ok(json.get(value, keys)?.require(Map[Any])?)
}

proc plist(value: Any, keys: List[Any]) -> Result[List[Any], Error] {
  Ok(json.get(value, keys)?.require(List[Any])?)
}

proc strings(value: Any, keys: List[Any]) -> Result[List[Str], Error] {
  Ok(json.get(value, keys)?.require(List[Str])?)
}

proc models_at(keys: List[Any]) -> Result[Map[Str], Error] {
  Ok(json.get(policy, keys)?.require(Map[Str])?)
}

pure inline_code(text: Str) -> List[Str] {
  [found.text[1..found.text.byte_len() - 1] for found in rx"`([^`\n]+)`".find(text)]
}

pure tally(items: List[Str]) -> Map[Int] {
  var counts: Map[Int] = {}
  for item in items {
    if item in counts.keys() {
      counts[item] = counts[item] + 1
    } else {
      counts[item] = 1
    }
  }
  counts
}

proc same_tally(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  xsh_test.expect(tally(got) == tally(want), f"{label}: expected {json.encode(tally(want))?}, got {json.encode(tally(got))?}")
}

pure sets_equal(got: List[Str], want: List[Str]) -> Bool {
  [item for item in got if item not in want].len() == 0 and [item for item in want if item not in got].len() == 0
}

proc same_set(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  let extra = [item for item in got if item not in want]
  let missing = [item for item in want if item not in got]
  xsh_test.expect(extra.len() == 0 and missing.len() == 0, f"{label}: unexpected {json.encode(extra)?}, missing {json.encode(missing)?}")
}

pure plain(cell: Str) -> Str {
  cell.replace("`", with: "").trim()
}

pure word_char(text: Str) -> Bool {
  text.count_chars() > 0 and rx"^[A-Za-z0-9_]$".find(text).len() == 1
}

pure boundary_before(text: Str, start: Int) -> Bool {
  start == 0 or !word_char(text[start - 1..start])
}

pure boundary_after(text: Str, end: Int) -> Bool {
  end >= text.byte_len() or !word_char(text[end..end + 1])
}

pure has_word(text: Str, pattern: Regex) -> Bool {
  var found = false
  for hit in pattern.find(text) {
    if boundary_before(text, hit.start) and boundary_after(text, hit.end) {
      found = true
    }
  }
  found
}

proc parse_blocks(text: Str, is_yaml: Bool) -> Result[Blocks, Error] {
  let token = if is_yaml { "# policy:" } else { "<!-- policy:" }
  let marker = if is_yaml { rx"(?m)^# policy:(?:begin|end) [a-z0-9-]+$" } else { rx"(?m)^<!-- policy:(?:begin|end) [a-z0-9-]+ -->$" }
  let candidates = [line for line in text.lines() if token in line]
  let matches = marker.find(text)
  return refuse_blocks("malformed generated policy marker") when candidates.len() != matches.len()
  var names: List[Str] = []
  var bodies: Map[Str] = {}
  var active = ""
  var begin = 0
  for found in matches {
    var inner = found.text[token.byte_len()..found.text.byte_len()]
    if !is_yaml {
      inner = inner[0..inner.byte_len() - 4]
    }
    let parts = inner.split(" ")
    let kind = parts[0]
    let name = parts[1]
    if kind == "begin" {
      return refuse_blocks(f"duplicate or nested generated policy block: {name}") when !active.is_empty() or name in names
      active = name
      begin = found.end
      names = names + [name]
    } else {
      return refuse_blocks(f"unmatched generated policy block: {name}") when active != name
      bodies[name] = text[begin..found.start]
      active = ""
    }
  }
  return refuse_blocks(f"unclosed generated policy block: {active}") when !active.is_empty()
  Ok(Blocks(names: names, bodies: bodies))
}

proc html_blocks(relative: Str) -> Result[Blocks, Error] {
  parse_blocks(read(relative)?, false)
}

proc yaml_blocks(relative: Str) -> Result[Blocks, Error] {
  parse_blocks(read(relative)?, true)
}

proc body(blocks: Blocks, name: Str, label: Str) -> Result[Str, Error] {
  return Err(xsh_test.TestError.Failed(f"{label}: no generated block {name} in {json.encode(blocks.names)?}")) when name not in blocks.names
  Ok(blocks.bodies[name])
}

pure strip_pipes(line: Str) -> Str {
  var text = line.trim()
  for _ in range(text.byte_len()) {
    if text.starts_with("|") {
      text = text[1..text.byte_len()]
    }
  }
  for _ in range(text.byte_len()) {
    if text.ends_with("|") {
      text = text[0..text.byte_len() - 1]
    }
  }
  text
}

pure split_row(line: Str) -> List[Str] {
  [cell.trim() for cell in strip_pipes(line).split("|")]
}

proc table_from(lines: List[Str]) -> Result[Table, Error] {
  let header = split_row(lines[0])
  var rows: List[Map[Str]] = []
  for line in [lines[index] for index in range(1, lines.len())] {
    let cells = split_row(line)
    let separator = [cell for cell in cells if rx"^:?-{3,}:?$".find(cell).len() == 0]
    if separator.len() > 0 {
      return refuse_table("generated Markdown table row width mismatch") when cells.len() != header.len()
      var row: Map[Str] = {}
      for index in range(header.len()) {
        row[header[index]] = cells[index]
      }
      rows = rows + [row]
    }
  }
  Ok(Table(rows: rows))
}

proc markdown_tables(text: Str) -> Result[List[Table], Error] {
  var tables: List[Table] = []
  var pending: List[Str] = []
  for line in text.lines() + [""] {
    if line.starts_with("|") {
      pending = pending + [line]
    } else {
      if pending.len() >= 2 {
        tables = tables + [table_from(pending)?]
      }
      pending = []
    }
  }
  Ok(tables)
}

proc cell(row: Map[Str], key: Str) -> Result[Str, Error] {
  return Err(xsh_test.TestError.Failed(f"missing column {key} in {json.encode(row.keys())?}")) when key not in row.keys()
  Ok(row[key])
}

proc route_segments(text: Str) -> Result[List[Segment], Error] {
  return Ok([]) when inline_code(text).len() == 0
  var segments: List[Segment] = []
  for part in text.split(";") {
    let words = part.split("`")
    let closed = if words.len() == 7 {
      words[4].trim() == ", runtime" and words[4].starts_with(",") and !words[5].is_empty() and words[6].trim() == ")" and words[6].starts_with(")")
    } else {
      words.len() == 5 and words[4].trim() == ")" and words[4].starts_with(")")
    }
    let valid = closed and words[2].trim() == "(" and !words[0].trim().is_empty()
    return Err(xsh_test.TestError.Failed(f"malformed generated route: {part}")) when !valid
    segments = segments + [Segment(label: words[0].trim().lower().replace(" ", with: "-"), model: words[1], effort: words[3])]
  }
  Ok(segments)
}

proc fields_of(block: Str) -> Result[Fields, Error] {
  var scalars: Map[Str] = {}
  var lists: Map[List[Str]] = {}
  var current = ""
  for line in block.trim().lines() {
    if !line.trim().is_empty() and !line.starts_with("# Generated") {
      if line.starts_with("  - ") {
        return refuse_fields("generated YAML list item without a key") when current.is_empty()
        lists[current] = lists[current] + [line[4..line.byte_len()].trim()]
      } else {
        return refuse_fields(f"unexpected generated YAML indentation: {line}") when line.starts_with(" ")
        let parts = line.split(":")
        return refuse_fields(f"malformed generated YAML line: {line}") when parts.len() < 2
        let key = parts[0].trim()
        let value = line[parts[0].byte_len() + 1..line.byte_len()].trim()
        if !value.is_empty() {
          scalars[key] = value
          current = ""
        } else {
          lists[key] = []
          current = key
        }
      }
    }
  }
  Ok(Fields(scalars: scalars, lists: lists))
}

proc scalars_are(label: Str, fields: Fields, want: Map[Str]) -> Result[Unit, Error] {
  xsh_test.expect(fields.scalars == want and fields.lists.keys().len() == 0,
                  f"{label}: expected {json.encode(want)?}, got {json.encode(fields.scalars)?} and lists {json.encode(fields.lists.keys())?}")
}

proc routes_for(tier: Str) -> Result[List[Route], Error] {
  var found: List[Route] = []
  for item in json.get(policy, ["rootRoutes", tier], []).require(List[Any])? {
    let provider = json.get(item, ["providerID"], json.get(item, ["provider"], "")).require(Str)?
    found = found + [Route(executor: pstr(item, ["executor"])?, provider: provider, model: pstr(item, ["model"])?, effort: pstr(item, ["effort"])?)]
  }
  Ok(found)
}

proc any_routes() -> Result[Bool, Error] {
  var present = false
  for tier in tiers {
    if routes_for(tier)?.len() > 0 {
      present = true
    }
  }
  Ok(present)
}

pure segment_of(route: Route) -> Segment {
  Segment(label: route.executor, model: if route.executor in ["pi", "fx", "xfx"] { route.provider + "/" + route.model } else { route.model }, effort: route.effort)
}

proc pins_at(keys: List[Any]) -> Result[Map[Pin], Error] {
  var found: Map[Pin] = {}
  for {key, value} in pmap(policy, keys)? {
    let effort = json.get(value, ["effort"], "").require(Str)?
    let selector = json.get(value, ["selector"], "").require(Str)?
    found[key] = Pin(name: pstr(value, ["name"])?, model: pstr(value, ["model"])?, effort: effort, selector: selector,
                     has_effort: "effort" in pmap(value, [])?.keys())
  }
  Ok(found)
}

proc fixture() -> Result[Fixture, Error] {
  Ok(Fixture(text: read(skill_path)?, skill: html_blocks(skill_path)?, pins: html_blocks(pins_path)?))
}

pure section(body: Str, label: Str) -> Str {
  let lines = body.split("\n")
  var first = 0 - 1
  for index in range(lines.len()) {
    if first < 0 and lines[index].starts_with("**" + label) {
      first = index
    }
  }
  if first < 0 {
    ""
  } else {
    var last = lines.len()
    for index in range(first + 1, lines.len()) {
      if last == lines.len() and lines[index].starts_with("**") {
        last = index
      }
    }
    [lines[index] for index in range(first, last)].join("\n").trim()
  }
}

proc block(fx: Fixture, name: Str) -> Result[Str, Error] {
  var label = ""
  for entry in native_labels() {
    if entry.harness == name {
      label = entry.label
    }
  }
  if !label.is_empty() or name == "native-fallback" {
    let native = body(fx.pins, "native-parents", "pins")?
    if name == "native-fallback" {
      Ok([found for found in [section(native, "Claude Code"), section(native, "Codex")] if !found.is_empty()].join("\n\n"))
    } else {
      Ok(section(native, label))
    }
  } else {
    body(fx.skill, name, "skill")
  }
}

proc summary_identifiers(text: Str, bridge_identifier: Bool) -> Result[Unit, Error] {
  if !bridge {
    var expected = ["god"] + banned
    if harness["xfx"] {
      let tiers = pmap(policy, ["xfxWorker", "tiers"])?
      let models = [f"{pstr(pmap(tiers[tier], [])?, ["provider"])?}/{pstr(pmap(tiers[tier], [])?, ["model"])?}" for tier in tiers.keys()] |> unique-by .
      expected = expected + [@models, @[pstr(pmap(tiers[tier], [])?, ["effort"])? for tier in tiers.keys()],
        "subagent", "subagent start", "question", "subagent answer", "steer", "cancel", "resume", "status", "list",
        "xfx observe --json", "session-inspect inspect xfx <ID>", "sh tools/session/records-mcp.sh"]
    }
    same_tally("summary identifiers", inline_code(text), expected)?
    xsh_test.has("summary", text, "native subagents directly")?
    xsh_test.has("summary", text, "bridge is disabled in harnesses.json")?
    xsh_test.lacks("summary", text, "Blocked. No enabled route")?
    xsh_test.lacks("summary", text, "Fail closed")
  } else {
    var expected = tiers + ["expert", "god"]
    let expert = routes_for("expert")?
    let xfx_runtime = json.get(policy, ["xfxWorker", "runtimeVersion"], "").require(Str)?
    for route in expert {
      expected = expected + [segment_of(route).model, route.effort]
      if route.executor == "xfx" and xfx_runtime != "" { expected = expected + [xfx_runtime] }
    }
    if "openai" in [route.provider for route in expert] { expected = expected + ["pi-codex-api"] }
    if harness["pi"] and harness["openrouter"] {
      for route in routes_for("scout")? {
        if route.executor == "pi" and route.provider == "openrouter" {
          expected = expected + [route.model]
        }
      }
    }
    if harness["claude"] {
      expected = expected + ["opus", "medium"]
    }
    expected = expected + banned
    if bridge_identifier {
      expected = expected + ["subagent-bridge"]
    }
    same_tally("summary identifiers", inline_code(text), expected)
  }
}

proc route_table() -> Result[Unit, Error] {
  let found = markdown_tables(body(html_blocks(readme_path)?, "routing-summary", "readme")?)?
  if !bridge {
    if !harness["xfx"] {
      xsh_test.same_int("route tables", found.len(), 0)?
      xsh_test.has("readme", body(html_blocks(readme_path)?, "routing-summary", "readme")?, "no XFX-native tier is enabled")?
      return Ok(())
    }
    xsh_test.same_int("route tables", found.len(), 1)?
    let rows = found[0].rows
    xsh_test.expect(rows.len() == tiers.len(), "XFX tier rows do not match the policy tiers")?
    same_set("columns", rows[0].keys(), ["Tier", "XFX profile", "Model", "Effort"])?
    let pins = pmap(policy, ["xfxWorker", "tiers"])?
    for index in range(tiers.len()) {
      let tier = tiers[index]
      let pin = pmap(pins[tier], [])?
      let row = rows[index]
      xsh_test.same("tier", plain(cell(row, "Tier")?), tier)?
      xsh_test.same("profile", plain(cell(row, "XFX profile")?), tier)?
      xsh_test.same("model", plain(cell(row, "Model")?), f"{pstr(pin, ["provider"])?}/{pstr(pin, ["model"])?}")?
      xsh_test.same("effort", plain(cell(row, "Effort")?), pstr(pin, ["effort"])?)?
    }
    return Ok(())
  }
  xsh_test.same_int("route tables", found.len(), 1)?
  let rows = found[0].rows
  xsh_test.expect([cell(row, "Tier")? for row in rows] == tiers, "route table tiers do not match the policy tiers")?
  for row in rows {
    let routes = routes_for(cell(row, "Tier")?)?
    let primary = route_segments(cell(row, "Primary")?)?
    let fallback = route_segments(cell(row, "Fallback (in order)")?)?
    xsh_test.expect(primary == (if routes.len() > 0 { [segment_of(routes[0])] } else { [] }), f"primary routes differ for {cell(row, "Tier")?}")?
    let rest = if routes.len() > 1 { [segment_of(routes[index]) for index in range(1, routes.len())] } else { [] }
    xsh_test.expect(fallback == rest, f"fallback routes differ for {cell(row, "Tier")?}")?
  }
  Ok()
}

proc nesting_table() -> Result[Unit, Error] {
  let found = markdown_tables(body(html_blocks(readme_path)?, "pi-nesting", "readme")?)?
  if !harness["pi"] or !harness["opencode-go"] {
    xsh_test.same_int("nesting tables", found.len(), 0)
  } else {
    xsh_test.same_int("nesting tables", found.len(), 1)?
    let rows = found[0].rows
    let delegation = pmap(policy, ["nativePi", "delegation"])?
    same_set("delegation tiers", delegation.keys(), tiers)?
    xsh_test.expect([cell(row, "Pi parent")?.trim().split(" ")[0] for row in rows] == tiers, "nesting table tiers do not match the policy tiers")?
    for row in rows {
      let tier = cell(row, "Pi parent")?.trim().split(" ")[0]
      let children = [child.trim() for child in cell(row, "Allowed nested child")?.split(",")]
      xsh_test.expect(children == strings(policy, ["nativePi", "delegation", tier])?, f"nested children differ for {tier}")?
    }
    Ok()
  }
}

proc generated_policy_blocks_exist_exactly_once(fx: Fixture) -> Result[Unit, Error] {
  let expectations = [
    Expectation(path: skill_path, names: ["devin-entry", "routing-intro", "go-boundary", "expert-guidance", "coordinator-lanes", "devin-review",
                                           "nesting", "pin-check", "native-scope", "bridge", "xfx-dispatch"]),
    Expectation(path: pins_path, names: ["native-parents", "xfx-native", "coordinator-lanes"]),
    Expectation(path: "dotfiles/base/.agents/instructions/AGENTS.md", names: ["delegation", "routing-advice", "shared-rules"]),
    Expectation(path: "dotfiles/base/.agents/instructions/lean.md", names: ["delegation", "shared-rules"]),
    Expectation(path: readme_path, names: ["routing-summary", "pi-nesting"]),
    Expectation(path: "docs/pi.md", names: ["routing-summary"]),
    Expectation(path: "docs/agent-setup.md", names: ["routing-summary", "capability-definitions", "capability-matrix", "capability-evidence"]),
  ]
  for entry in expectations {
    same_set(entry.path, html_blocks(entry.path)?.names, entry.names)?
  }
  var paths: List[Str] = []
  for pin in pins_at(["antigravityDirect", "tiers"])?.values() {
    paths = paths + ["dotfiles/base/.gemini/config/agents/" + pin.name + ".md"]
  }
  for pin in pins_at(["copilotNative"])?.values() {
    paths = paths + ["dotfiles/base/.copilot/agents/" + pin.name + ".agent.md"]
  }
  for pin in pins_at(["devinNative"])?.values() {
    paths = paths + ["dotfiles/base/.config/devin/agents/" + pin.name + ".md"]
  }
  for relative in paths {
    same_set(relative, yaml_blocks(relative)?.names, ["native-agent"])?
  }
  Ok()
}

proc delegation_path_matches_bridge_switch(fx: Fixture) -> Result[Unit, Error] {
  let routing = block(fx, "routing-intro")?
  summary_identifiers(routing, any_routes()?)?
  if !bridge {
    xsh_test.expect(!any_routes()?, "root routes exist while the bridge is disabled")?
    xsh_test.has("routing-intro", routing, if harness["xfx"] { "XFX-native delegation and native harness subagents" } else { "Native subagents in every harness" })?
    xsh_test.has("routing-intro", routing, "The shared bridge is disabled in harnesses.json")?
    xsh_test.has("routing-intro", routing, "If a harness has no native subagent capability, the parent does the work")?
    xsh_test.lacks("routing-intro", routing, "Blocked. No enabled route")?
    xsh_test.lacks("routing-intro", routing, "Fail closed")?
    xsh_test.same("bridge block", block(fx, "bridge")?.trim(), "")?
    xsh_test.expect(!rx"worker_(?:model_check|start|resume|steer|reply|handoff|cancel)".matches(fx.text), "bridge worker tools are named while the bridge is disabled")?
    for hit in rx"worker_[a-z_]+".find(fx.text) {
      xsh_test.expect(hit.text in ["worker_list", "worker_status", "worker_receipts"], "unexpected worker_ identifier: " + hit.text)?
    }
    xsh_test.lacks("skill", fx.text, "subagent-bridge scope-check")?
    xsh_test.lacks("skill", fx.text, "Return to the bridge when capacity recovers")?
    xsh_test.lacks("skill", fx.text, "Blocked. No enabled route")?
    xsh_test.lacks("skill", fx.text, "Fail closed")?
    xsh_test.has("nesting", block(fx, "nesting")?, "native harness's configured depth")?
    let dispatch = block(fx, "xfx-dispatch")?
    if harness["xfx"] {
      for needle in ["`subagent start`", "`admission`", "`writable_paths`", "`base_revision`", "`acceptance_proof`", "`stop_on`",
                     "`subagent wait`", "`subagent answer`", "`subagent steer`", "`subagent cancel`", "`subagent resume`", "`subagent status`", "`subagent list`",
                     "`question`", "`owner_history`", "`subagent.routes`", "exhaustion.json", "`xfx observe --json`", "`session-inspect inspect xfx <ID> --json`",
                     "`sh tools/session/records-mcp.sh`", "`worker_list`", "`worker_status`", "`worker_receipts`", "`tool_scope_error`", "`stopped_on`", "`xd.lease`", "`xd.worker`"] {
        xsh_test.has("xfx-dispatch", dispatch, needle)?
      }
      xsh_test.has("xfx-dispatch", dispatch, "No harness MCP registration is installed while the bridge is off")?
      xsh_test.has("xfx-dispatch", dispatch, "children are leaves")?
    } else {
      xsh_test.same("xfx-dispatch", dispatch.trim(), "")?
      xsh_test.lacks("routing-intro", routing, "XFX")?
    }
    if harness["pi"] {
      xsh_test.has("go-boundary", block(fx, "go-boundary")?, "Pi's native subagent tool")
    } else {
      xsh_test.same("go-boundary", block(fx, "go-boundary")?.trim(), "")
    }
  } else {
    for entry in native_labels() {
      if harness[entry.harness] {
        xsh_test.has("routing-intro", routing, entry.label)?
      } else {
        xsh_test.lacks("routing-intro", routing, entry.label)?
      }
    }
    let methods = ["worker_model_check", "worker_start", "worker_status", "worker_resume"]
    var gathered = false
    var paragraph_start = 0
    var paragraphs: List[Str] = []
    for hit in rx"\n\s*\n".find(fx.text) {
      paragraphs = paragraphs + [fx.text[paragraph_start..hit.start]]
      paragraph_start = hit.end
    }
    paragraphs = paragraphs + [fx.text[paragraph_start..fx.text.byte_len()]]
    for paragraph in paragraphs {
      if [method for method in methods if "`" + method + "`" in paragraph].len() == methods.len() {
        gathered = true
      }
    }
    xsh_test.expect(gathered, "no paragraph names the worker lifecycle methods together")?
    xsh_test.has("skill", fx.text, "`subagent-bridge`")
  }
}

proc generated_policy_has_distinct_root_and_native_domains(fx: Fixture) -> Result[Unit, Error] {
  xsh_test.expect(tiers.len() == 4, f"unexpected tiers {json.encode(tiers)?}")?
  same_set("rootRoutes", pmap(policy, ["rootRoutes"])?.keys(), tiers)?
  same_set("goModels", pmap(policy, ["nativePi", "goModels"])?.keys(), tiers)?
  same_set("openRouterModels", pmap(policy, ["nativePi", "openRouterModels"])?.keys(), tiers)?
  xsh_test.expect("devinModels" not in pmap(policy, ["nativePi"])?.keys(), "Devin is native-only")?
  var executors: List[Str] = []
  for tier in tiers {
    for route in routes_for(tier)? {
      executors = executors + [route.executor]
      if route.executor == "pi" and route.provider == "openai" {
        # The direct OpenAI API-credit route is a Pi SDK worker on its own switch; the Pi harness switch is off.
        xsh_test.expect(harness["pi-codex-api"], "pi-codex-api is disabled")?
      } else if route.executor == "xfx" {
        xsh_test.expect(harness["xfx"] and harness["xfx-worker"], "XFX workers are disabled")?
        let provider_switch = if route.provider == "gateway" { "vercel-token-pass" } else if route.provider == "openrouter" { "openrouter" } else if route.provider == "subscription" { "xfx-subscription" } else { "" }
        if provider_switch != "" { xsh_test.expect(harness[provider_switch], f"{route.provider} is disabled")? }
      } else {
        xsh_test.expect(harness[route.executor], f"{route.executor} is disabled")?
        if route.executor == "pi" {
          xsh_test.expect(route.provider != "devin", "Devin is native-only")?
          let provider_switch = if route.provider == "vercel-ai-gateway" { "vercel-token-pass" } else if route.provider == "openai" { "pi-codex-api" } else { route.provider }
          xsh_test.expect(harness[provider_switch], f"{route.provider} is disabled")?
        }
      }
      if route.executor == "codex" {
        xsh_test.expect(harness["codex-bridge-worker"], "Codex bridge workers are disabled")?
      }
      for family in banned {
        xsh_test.expect(route.model != family and !route.model.starts_with(family + "-"), f"{route.model} is a banned family")?
      }
    }
  }
  let expert_routes = routes_for("expert")?
  let expert_providers = [route.provider for route in expert_routes if route.executor == "pi"]
  let non_pi = [route for route in expert_routes if route.executor != "pi"]
  xsh_test.expect([route.executor for route in non_pi] == ["xfx" for _ in non_pi], "an expert route is neither Pi nor XFX")?
  if !bridge {
    xsh_test.expect(executors == [], "root routes exist while the bridge is disabled")?
  } else if harness["xfx"] and harness["xfx-worker"] {
    let expected_xfx = [name for name in ["opencode-go", "gateway", "openrouter"] if (name != "gateway" or harness["vercel-token-pass"]) and (name != "openrouter" or harness["openrouter"])]
    xsh_test.expect([route.provider for route in non_pi] == expected_xfx, f"unexpected expert XFX providers {json.encode([route.provider for route in non_pi])?}")?
  } else {
    xsh_test.expect(non_pi == [], "XFX routes exist while the XFX worker switches are off")?
  }
  let expected_providers = [name for name in ["openai", "opencode-go", "vercel-ai-gateway", "openrouter"] if name in expert_providers]
  xsh_test.expect(expert_providers == expected_providers, f"unexpected expert providers {json.encode(expert_providers)?}")?
  xsh_test.expect("antigravity" not in executors, "antigravity is a root route")?
  xsh_test.expect("god" not in pmap(policy, ["rootRoutes"])?.keys(), "god is a root route")?
  route_table()?
  nesting_table()?
  summary_identifiers(body(html_blocks("docs/pi.md")?, "routing-summary", "pi.md")?, false)?
  summary_identifiers(body(html_blocks("docs/agent-setup.md")?, "routing-summary", "agent-setup.md")?, false)?
  let readme = body(html_blocks(readme_path)?, "routing-summary", "readme")?
  summary_identifiers(readme.split("\n\n")[0], false)
}

proc direct_antigravity_models_require_an_availability_check(fx: Fixture) -> Result[Unit, Error] {
  xsh_test.lacks("instructions", read("dotfiles/base/.agents/instructions/AGENTS.md")?, "Antigravity main:")?
  let delegation = body(html_blocks("dotfiles/base/.gemini/config/AGENTS.md")?, "delegation", "gemini")?
  let parts = delegation.split("\n- ")
  let direct = if "Antigravity main:" in delegation { parts[parts.len() - 1] } else { "" }
  if !harness["antigravity"] {
    xsh_test.same("direct", direct.trim(), "")?
    xsh_test.same("antigravity block", block(fx, "antigravity")?, "")
  } else {
    let models = strings(policy, ["antigravityDirect", "models"])?
    var routed: List[Str] = []
    for tier in tiers {
      for route in routes_for(tier)? {
        routed = routed + [route.model]
      }
    }
    for model in models {
      xsh_test.has("direct", direct, "`" + model + "`")?
      xsh_test.expect(model not in routed, f"{model} is a root route")?
    }
    let pins = pins_at(["antigravityDirect", "tiers"])?
    same_set("antigravity tiers", pins.keys(), tiers)?
    var expected = [pstr(policy, ["antigravityDirect", "main", "model"])?, pstr(policy, ["antigravityDirect", "main", "effort"])?,
                    pstr(policy, ["antigravityDirect", "interactive", "model"])?, pstr(policy, ["antigravityDirect", "interactive", "effort"])?,
                    pstr(policy, ["antigravityDirect", "god", "model"])?, pstr(policy, ["antigravityDirect", "god", "effort"])?, "usr-*"]
    for tier in tiers {
      expected = expected + [pins[tier].name, pins[tier].model, pins[tier].effort]
    }
    expected = expected + ["subagent-bridge", "model: flash/pro", "agy models"] + models + [pstr(policy, ["antigravityDirect", "manualCarbon"])?]
    same_tally("direct identifiers", inline_code(direct), expected)?
    let antigravity = block(fx, "antigravity")?
    let found = markdown_tables(antigravity)?
    xsh_test.same_int("tables", found.len(), 1)?
    let rows = found[0].rows
    same_set("columns", rows[0].keys(), ["Tier", "Native agent", "Target model", "Target effort", "CLI selector"])?
    xsh_test.expect([cell(row, "Tier")? for row in rows] == tiers, "antigravity table tiers do not match the policy tiers")?
    for index in range(tiers.len()) {
      let pin = pins[tiers[index]]
      let row = rows[index]
      xsh_test.same("native agent", plain(cell(row, "Native agent")?), pin.name)?
      xsh_test.same("target model", plain(cell(row, "Target model")?), pin.model)?
      xsh_test.same("target effort", plain(cell(row, "Target effort")?), pin.effort)?
      xsh_test.same("selector", plain(cell(row, "CLI selector")?), pin.selector)?
      let fields = fields_of(body(yaml_blocks("dotfiles/base/.gemini/config/agents/" + pin.name + ".md")?, "native-agent", pin.name)?)?
      xsh_test.same("model", fields.scalars["model"], pin.selector)?
      xsh_test.same("subagent", fields.scalars["subagent"], "true")?
      xsh_test.same("mainAgent", fields.scalars["mainAgent"], "false")?
      xsh_test.expect(pin.model not in fields.scalars.values(), f"{pin.model} is a profile value")?
    }
    for identifier in ["agy", "invoke_subagent", "usr-*"] {
      xsh_test.has("antigravity block", antigravity, "`" + identifier + "`")?
    }
    Ok()
  }
}

proc orchestrate_uses_the_active_pin_check(fx: Fixture) -> Result[Unit, Error] {
  let check = block(fx, "pin-check")?
  if bridge {
    xsh_test.has("pin-check", check, "`worker_model_check`")?
    xsh_test.has("pin-check", check, readme_path)?
  } else {
    xsh_test.has("pin-check", check, "Use the native tier mappings in [references/pins.md]")?
    xsh_test.has("pin-check", check, "worker tools are disabled")?
    xsh_test.lacks("skill", fx.text, "`worker_model_check`")?
  }
  for table in markdown_tables(fx.text)? {
    if table.rows.len() > 0 {
      xsh_test.expect(!sets_equal(table.rows[0].keys(), ["Tier", "Primary", "Fallback (in order)"]), "the skill carries a generated route table")?
    }
  }
  route_table()
}

proc no_old_mcp_registration(fx: Fixture) -> Result[Unit, Error] {
  let codex = read("dotfiles/base/.codex/config.toml")?
  var section = ""
  var found = false
  var inside = false
  for line in codex.lines() {
    if line == "[mcp_servers.subagent-bridge]" {
      found = true
      inside = true
    } else if inside and line.starts_with("[") {
      inside = false
    } else if inside {
      section = section + line + "\n"
    }
  }
  if bridge and harness["codex"] {
    xsh_test.expect(found, "missing subagent-bridge MCP section")?
    xsh_test.has("section", section, "command = \"subagent-bridge\"")?
    xsh_test.has("section", section, "\"mcp\"")?
  } else {
    xsh_test.expect(!found, "disabled bridge must not be registered with Codex")?
  }
  xsh_test.lacks("codex", codex, "pi-subagent-bridge")?
  let opencode = json.decode(read("dotfiles/base/.config/opencode/opencode.json")?)?
  xsh_test.lacks("opencode mcp", json.encode(json.get(opencode, ["mcp"], {}))?, "subagent-bridge")?
  xsh_test.lacks("opencode", json.encode(opencode)?, "pi-subagent-bridge")
}

pure mappings(text: Str, pattern: Regex, effort_at: Int) -> List[Str] {
  var found: List[Str] = []
  for hit in pattern.find(text) {
    if boundary_before(text, hit.start) {
      let parts = hit.text.split("`")
      let effort = if effort_at > 0 { parts[effort_at] } else { "" }
      found = found + [f"{hit.text.split(":")[0].trim()}|{parts[1]}|{effort}"]
    }
  }
  found
}

proc hook_commands() -> Result[List[Str], Error] {
  let settings = json.decode(read("dotfiles/base/.claude/settings.json")?)?
  var commands: List[Str] = []
  for entry in json.get(settings, ["hooks", "PreToolUse"], []).require(List[Any])? {
    for hook in json.get(entry, ["hooks"], []).require(List[Any])? {
      commands = commands + [json.get(hook, ["command"], "").require(Str)?]
    }
  }
  Ok(commands)
}

proc native_subagents_cover_claude_code(fx: Fixture) -> Result[Unit, Error] {
  let native = block(fx, "native-fallback")?
  if !harness["claude"] {
    xsh_test.lacks("native-fallback", native, "**Claude Code native subagents:**")
  } else {
    let claude = native.split("**Codex native subagents:**")[0]
    let fallback_tiers = strings(policy, ["nativeFallback", "tiers"])?
    let claude_models = models_at(["nativeFallback", "claudeModels"])?
    same_set("claudeModels", claude_models.keys(), fallback_tiers)?
    same_tally("claude mappings", mappings(claude, rx"(?:scout|mechanic|worker|expert)\s*:\s*`[^`]+`\s*\(`[^`]+`\)", 3),
               [f"{tier}|{claude_models[tier]}|{pstr(policy, ["claudeNative", tier, "effort"])?}" for tier in fallback_tiers])?
    xsh_test.expect("expert" not in fallback_tiers, "expert is a fallback tier")?
    xsh_test.expect("expert" not in claude_models.keys(), "expert has a Claude model")?
    xsh_test.expect("expert" in inline_code(claude), "expert is not named in code")?
    if bridge {
      xsh_test.has("claude", claude, "`USR_DELEGATION=native`")?
      xsh_test.has("skill", fx.text, "subagent-bridge scope-check CWD SCOPE_JSON_FILE BRANCH --register TITLE")?
      xsh_test.has("skill", fx.text, "subagent-bridge scope-check --lane ID")?
    } else {
      xsh_test.has("claude", claude, "Use tier-matched native subagents directly")?
      xsh_test.has("claude", claude, "no bridge lane registration is needed")?
      xsh_test.has("claude", claude, "`opus` with `medium` effort")?
      xsh_test.lacks("claude", claude, "USR_DELEGATION")?
    }
    for relative in contract_paths {
      let generated = body(html_blocks(relative)?, "delegation", relative)?
      if bridge and routed {
        xsh_test.has(relative, generated, "`USR_DELEGATION=native`")?
        xsh_test.expect("quota" in generated or "exhaust" in generated, f"{relative}: no quota or exhaust wording")?
      } else if bridge {
        xsh_test.has(relative, generated, "Bridge delegation is blocked; use only the Claude Code native lanes")?
      } else {
        xsh_test.has(relative, generated, "native subagents directly")?
        xsh_test.has(relative, generated, "without bridge probes, fallback or lane registration")?
        xsh_test.lacks(relative, generated, "USR_DELEGATION")?
      }
    }
    let gates = [command for command in hook_commands()? if "tier-gate" in command]
    xsh_test.expect(gates.len() == 0, f"tier-gate hooks remain: {json.encode(gates)?}")?
    xsh_test.expect(!fp"{root}/dotfiles/base/.local/bin/agent-tier-gate".exists()?, "agent-tier-gate exists")
  }
}

proc native_subagents_cover_codex(fx: Fixture) -> Result[Unit, Error] {
  let native = block(fx, "native-fallback")?
  let heading = "**Codex native subagents:**"
  if !harness["codex"] {
    xsh_test.lacks("native-fallback", native, heading)
  } else {
    xsh_test.has("native-fallback", native, heading)?
    let before = native.split(heading)[0]
    let codex = native[before.byte_len() + heading.byte_len()..native.byte_len()]
    let fallback_tiers = strings(policy, ["nativeFallback", "tiers"])?
    let codex_models = models_at(["nativeFallback", "codexModels"])?
    let codex_efforts = models_at(["nativeFallback", "codexEfforts"])?
    same_set("codexModels", codex_models.keys(), fallback_tiers)?
    same_set("codexEfforts", codex_efforts.keys(), fallback_tiers)?
    let pins = pmap(policy, ["codexNative"])?
    var expected: List[Str] = []
    for {key, value} in pins {
      expected = expected + [f"{key}|{pstr(value, ["model"])?}|{pstr(value, ["effort"])?}"]
    }
    same_tally("codex mappings", mappings(codex, rx"(?:scout|mechanic|worker|expert|god)\s*:\s*`[^`]+`\s*\(`[^`]+`\)", 3), expected)?
    xsh_test.expect("expert" not in codex_models.keys(), "expert has a fallback model")?
    xsh_test.expect("god" not in codex_models.keys(), "god has a fallback model")?
    for tier in fallback_tiers {
      xsh_test.same(tier, pstr(pins[tier], ["model"])?, codex_models[tier])?
      xsh_test.same(tier, pstr(pins[tier], ["effort"])?, codex_efforts[tier])?
      xsh_test.same_int(tier, pmap(pins[tier], [])?.keys().len(), 2)?
    }
    if bridge {
      xsh_test.has("codex", codex, "`USR_DELEGATION=native`")?
      xsh_test.has("codex", codex, "`expert` and `god` assignments always use these native lanes")?
    } else {
      xsh_test.has("codex", codex, "Use tier-matched native subagents directly")?
      xsh_test.lacks("codex", codex, "USR_DELEGATION")?
    }
    for needle in ["If a configured pin is unavailable, report that lane unavailable", "do not route around a refusal",
                   "`fork_turns=\"none\"` with a self-contained brief", "unspecified-child defaults",
                   "No hook gates native subagents"] {
      xsh_test.has("codex", codex, needle)?
    }
    xsh_test.lacks("codex", codex, "cybersecurity")?
    xsh_test.lacks("codex", codex, "fresh session on")?
    for relative in global_paths {
      let generated = body(html_blocks(relative)?, "delegation", relative)?
      xsh_test.has(relative, generated, "Codex native subagents")?
      xsh_test.has(relative, generated, "unspecified-child defaults")?
    }
    Ok()
  }
}

proc opencode_exception(fx: Fixture) -> Result[Unit, Error] {
  let section = block(fx, "opencode")?
  if !harness["opencode"] {
    xsh_test.same("opencode block", section, "")
  } else {
    let models = models_at(["opencode", "models"])?
    let efforts = models_at(["opencode", "efforts"])?
    let found = markdown_tables(section)?
    xsh_test.same_int("tables", found.len(), 1)?
    let rows = found[0].rows
    same_set("columns", rows[0].keys(), ["Tier", "Model", "Effort"])?
    var row_models: Map[Str] = {}
    var row_efforts: Map[Str] = {}
    for row in rows {
      let tier = cell(row, "Tier")?.trim().split(" ")[0]
      row_models[tier] = plain(cell(row, "Model")?)
      row_efforts[tier] = plain(cell(row, "Effort")?)
    }
    xsh_test.expect(row_models == models, f"models differ: {json.encode(row_models)?}")?
    xsh_test.expect(row_efforts == efforts, f"efforts differ: {json.encode(row_efforts)?}")?
    xsh_test.has("scout model", models["scout"], "free")?
    for identifier in ["subagent-bridge", "general", "explore", "shell", "edit"] {
      xsh_test.has("opencode block", section, "`" + identifier + "`")?
    }
    let config = json.decode(read("dotfiles/base/.config/opencode/opencode.json")?)?
    let agents = pmap(config, ["agents"])?
    for tier in efforts.keys() {
      xsh_test.same(tier, pstr(agents[tier], ["model"])?, models[tier] + "#" + efforts[tier])?
    }
    xsh_test.expect("god" not in agents.keys(), "god is an OpenCode agent")?
    var denied: List[Str] = []
    for rule in plist(agents["scout"], ["permissions"])? {
      denied = denied + [f"{pstr(rule, ["action"])?}|{pstr(rule, ["effect"])?}"]
    }
    xsh_test.expect("shell|deny" in denied, "scout may run the shell")?
    xsh_test.expect("edit|deny" in denied, "scout may edit")?
    xsh_test.has("opencode contract", body(html_blocks("dotfiles/base/.config/opencode/AGENTS.md")?, "delegation", "opencode")?, "OpenCode")?
    for relative in global_paths {
      xsh_test.lacks(relative, body(html_blocks(relative)?, "delegation", relative)?, "OpenCode")?
    }
    Ok()
  }
}

proc devin_native_agents_pin_swe21_variants(fx: Fixture) -> Result[Unit, Error] {
  let section = block(fx, "devin")?
  if !harness["devin"] {
    xsh_test.same("devin block", section, "")
  } else {
    let pins = pins_at(["devinNative"])?
    same_set("devinNative", pins.keys(), tiers)?
    let found = markdown_tables(section)?
    if harness["devin-free"] {
      xsh_test.same_int("tables", found.len(), 1)?
      same_set("columns", found[0].rows[0].keys(), ["Tier", "Native agent", "Model"])?
      xsh_test.expect([cell(row, "Tier")? for row in found[0].rows] == tiers, "devin table tiers do not match the policy tiers")?
    } else {
      xsh_test.same_int("tables", found.len(), 0)?
      xsh_test.has("devin block", section, "Fusion owns")?
    }
    for index in range(tiers.len()) {
      let tier = tiers[index]
      let pin = pins[tier]
      if harness["devin-free"] {
        let row = found[0].rows[index]
        xsh_test.same("native agent", plain(cell(row, "Native agent")?), pin.name)?
        xsh_test.same("model", plain(cell(row, "Model")?), pin.model)?
      }
      xsh_test.same("name", pin.name, "usr-" + tier)?
      xsh_test.same("model", pin.model, "swe-2-1-max")?
      let content = yaml_blocks("dotfiles/base/.config/devin/agents/" + pin.name + ".md")?
      scalars_are(pin.name, fields_of(body(content, "native-agent", pin.name)?)?, xsh_test.single("model", pin.model))?
    }
    let identifiers = if harness["devin-free"] { ["subagent-bridge", "run_subagent", "subagent_explore", "subagent_general"] } else { ["subagent-bridge"] }
    for identifier in identifiers {
      xsh_test.has("devin block", section, "`" + identifier + "`")?
    }
    let scout = read("dotfiles/base/.config/devin/agents/usr-scout.md")?
    for tool in ["exec", "edit", "write"] {
      xsh_test.lacks("usr-scout", scout, f"  - {tool}\n")?
    }
    Ok()
  }
}

proc copilot_native_pilot_has_required_pins_and_leaf_tools(fx: Fixture) -> Result[Unit, Error] {
  let pins = pins_at(["copilotNative"])?
  same_set("copilotNative", pins.keys(), tiers)?
  let section = block(fx, "copilot")?
  if !harness["copilot"] {
    xsh_test.same("copilot block", section, "")
  } else {
    let found = markdown_tables(section)?
    xsh_test.same_int("tables", found.len(), 1)?
    let rows = found[0].rows
    same_set("columns", rows[0].keys(), ["Tier", "Native agent", "Candidate model", "Effort"])?
    xsh_test.expect([cell(row, "Tier")? for row in rows] == tiers, "copilot table tiers do not match the policy tiers")?
    var executors: List[Str] = []
    for tier in tiers {
      for route in routes_for(tier)? {
        executors = executors + [route.executor]
      }
    }
    xsh_test.expect("copilot" not in executors, "copilot is a root route")?
    let settings = json.decode(read("dotfiles/base/.copilot/settings.json")?)?
    xsh_test.expect(pstr(settings, ["model"])? != "auto", "the Copilot model is auto")?
    xsh_test.expect(!json.get(settings, ["remoteExport"])?.require(Bool)?, "remoteExport is enabled")?
    xsh_test.same_int("maxDepth", json.get(settings, ["subagents", "maxDepth"])?.require(Int)?, 1)?
    for index in range(tiers.len()) {
      let tier = tiers[index]
      let pin = pins[tier]
      let row = rows[index]
      xsh_test.same("native agent", plain(cell(row, "Native agent")?), pin.name)?
      xsh_test.same("candidate model", plain(cell(row, "Candidate model")?), pin.model)?
      xsh_test.same("effort", plain(cell(row, "Effort")?), pin.effort)?
      xsh_test.same("name", pin.name, "usr-" + tier)?
      xsh_test.expect(pin.model.lower() != "auto", f"{tier} uses auto")?
      let profile = read("dotfiles/base/.copilot/agents/" + pin.name + ".agent.md")?
      let want: Map[Str] = {model: pin.model}
      var expected = want
      expected["reasoning-effort"] = pin.effort
      expected["model-policy"] = "required"
      scalars_are(pin.name, fields_of(body(parse_blocks(profile, true)?, "native-agent", pin.name)?)?, expected)?
      xsh_test.lacks(pin.name, profile, "reasoningEffort:")?
      xsh_test.lacks(pin.name, profile, "modelPolicy:")?
      xsh_test.has(pin.name, profile, "strict-tools-list: true")?
      xsh_test.has(pin.name, profile, "infer: false")?
      if tier == "scout" {
        let lines = [line for line in profile.lines() if line.starts_with("tools:")]
        xsh_test.expect(lines.len() > 0, f"missing scout tools for {tier}")?
        let listing = lines[0][6..lines[0].byte_len()].trim()
        xsh_test.expect(listing.starts_with("[") and listing.ends_with("]"), f"malformed scout tools {listing}")?
        xsh_test.expect(json.decode(listing)? == json.decode("[\"read\", \"grep\", \"glob\"]")?, f"unexpected scout tools {listing}")?
      }
    }
    for identifier in ["task", "Auto"] {
      xsh_test.has("copilot block", section, identifier)?
    }
    Ok()
  }
}

proc global_rule(fx: Fixture) -> Result[Unit, Error] {
  for relative in global_paths {
    let generated = body(html_blocks(relative)?, "delegation", relative)?
    if !harness["claude"] {
      xsh_test.has(relative, generated, "this harness is disabled in harnesses.json")?
    } else if !bridge {
      xsh_test.has(relative, generated, "native subagents directly")?
      xsh_test.has(relative, generated, "without bridge probes, fallback or lane registration")?
      if harness["xfx"] {
        xsh_test.has(relative, generated, "XFX sessions delegate through the native `subagent` tool")
      } else {
        xsh_test.lacks(relative, generated, "XFX")
      }
    } else if any_routes()? {
      xsh_test.has(relative, generated, "`subagent-bridge` by default")?
      xsh_test.has(relative, generated, "Claude Code expert work uses native")?
    } else {
      xsh_test.has(relative, generated, "blocked")?
    }
    xsh_test.has(relative, generated, "`orchestrate`")?
    xsh_test.has(relative, generated, "`god`")?
    for family in banned {
      xsh_test.has(relative, generated, "`" + family + "`")?
    }
    for entry in native_labels() {
      xsh_test.lacks(relative, generated, entry.label)?
    }
  }
  for entry in native_labels() {
    let generated = body(html_blocks(native_contract(entry.harness))?, "delegation", entry.harness)?
    if harness[entry.harness] {
      xsh_test.has(entry.harness, generated, entry.label)?
    } else {
      xsh_test.has(entry.harness, generated, "Delegation is blocked: this harness is disabled")?
    }
    xsh_test.has(entry.harness, generated, if harness[entry.harness] { "native" } else { "disabled in harnesses.json" })?
    xsh_test.lacks(entry.harness, generated, "`subagent-bridge` by default")?
  }
  let generated = body(html_blocks("dotfiles/base/.agents/instructions/AGENTS.md")?, "delegation", "AGENTS.md")?
  if !bridge and harness["claude"] {
    xsh_test.has("AGENTS.md", generated, "Use the Claude Code native tier mappings")?
    xsh_test.lacks("AGENTS.md", generated, "admits only Pi")
  } else if harness["claude"] and any_routes()? {
    xsh_test.has("AGENTS.md", generated, "Claude Code expert work uses native")
  } else {
    xsh_test.has("AGENTS.md", generated, "blocked")
  }
}

proc native_only_writer_scope_guards_ignore_the_bridge_switch(fx: Fixture) -> Result[Unit, Error] {
  let groups = [
    PinGroup(directory: "dotfiles/base/.gemini/config/agents", extension: ".md", pins: pins_at(["antigravityDirect", "tiers"])?),
    PinGroup(directory: "dotfiles/base/.copilot/agents", extension: ".agent.md", pins: pins_at(["copilotNative"])?),
    PinGroup(directory: "dotfiles/base/.config/devin/agents", extension: ".md", pins: pins_at(["devinNative"])?),
  ]
  for entry in groups {
    for {key, value} in entry.pins {
      let tier = key
      let pin = value
      let relative = entry.directory + "/" + pin.name + entry.extension
      let guards = html_blocks(relative)?
      if tier == "scout" {
        xsh_test.expect("lane-guard" not in guards.names, f"{relative}: the scout carries a lane guard")?
      } else {
        let lane_guard = body(guards, "lane-guard", relative)?
        xsh_test.expect(!has_word(read(relative)?, rx"(?i)push"), f"{relative}: names push")?
        for field in ["assigned worktree", "base revision", "writable paths", "acceptance proof"] {
          xsh_test.has(relative, lane_guard, field)?
        }
        xsh_test.has(relative, lane_guard, "missing native scope")?
        xsh_test.lacks(relative, lane_guard, "`subagent-bridge")?
        xsh_test.lacks(relative, lane_guard, "scope-check")?
        xsh_test.has(relative, lane_guard, "ACCEPTANCE: not met")?
      }
    }
  }
  let scope = block(fx, "native-scope")?
  xsh_test.has("native-scope", scope, "must push the reviewed lane branch before terminal handoff")?
  xsh_test.has("native-scope", scope, "never amend pre-existing commits")?
  xsh_test.has("native-scope", scope, "force-push")?
  if bridge {
    xsh_test.has("native-scope", scope, "subagent-bridge scope-check --lane ID")
  } else {
    for field in ["base revision", "writable paths", "acceptance proof", "stop conditions"] {
      xsh_test.has("native-scope", scope, field)?
    }
    xsh_test.has("native-scope", scope, "git diff --check")?
    xsh_test.has("native-scope", scope, "untracked paths and the final branch")?
    xsh_test.lacks("native-scope", scope, "`subagent-bridge")
  }
}

proc policy_claim_guidance(fx: Fixture) -> Result[Unit, Error] {
  for needle in ["make policy-claim", "make policy-release", "make policy-claims", "Before editing model policy"] {
    xsh_test.has("skill", fx.text, needle)?
  }
  Ok()
}

proc coordinator_headless_lanes_routing(fx: Fixture) -> Result[Unit, Error] {
  let skill_block = body(fx.skill, "coordinator-lanes", "skill")?
  let pins_block = body(fx.pins, "coordinator-lanes", "pins")?
  if !harness["antigravity"] {
    xsh_test.same("skill block", skill_block.trim(), "")?
    xsh_test.same("pins block", pins_block.trim(), "")
  } else {
    for text in [skill_block, pins_block] {
      for needle in ["`gemini-4-neon-medium`", "`gemini-helium-high`", "`gemini-helium-xhigh`", "`god`", "docs/antigravity-native.md"] {
        xsh_test.has("coordinator-lanes", text, needle)?
      }
    }
    xsh_test.has("skill block", skill_block, "not a change to any harness's native subagent pins")?
    xsh_test.has("pins block", pins_block, "agy -p")?
    xsh_test.has("pins block", pins_block, "--output-format stream-json")?
    xsh_test.has("pins block", pins_block, "requested <model>")?
    if harness["codex"] {
      xsh_test.has("skill block", skill_block, "do not route around a refusal")?
      xsh_test.has("pins block", pins_block, "codex exec")?
      xsh_test.has("pins block", pins_block, "turn.failed")?
      xsh_test.has("skill block", skill_block, "independent reviewer")?
    }
    Ok()
  }
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let fx = fixture()?
  match name {
    "generated-policy-blocks-exist-exactly-once" => generated_policy_blocks_exist_exactly_once(fx)
    "delegation-path-matches-bridge-switch" => delegation_path_matches_bridge_switch(fx)
    "generated-policy-has-distinct-root-and-native-domains" => generated_policy_has_distinct_root_and_native_domains(fx)
    "direct-antigravity-models-require-an-availability-check" => direct_antigravity_models_require_an_availability_check(fx)
    "orchestrate-uses-the-active-pin-check" => orchestrate_uses_the_active_pin_check(fx)
    "no-old-mcp-registration" => no_old_mcp_registration(fx)
    "native-subagents-cover-claude-code" => native_subagents_cover_claude_code(fx)
    "native-subagents-cover-codex" => native_subagents_cover_codex(fx)
    "opencode-exception" => opencode_exception(fx)
    "devin-native-agents-pin-swe21-variants" => devin_native_agents_pin_swe21_variants(fx)
    "copilot-native-pilot-has-required-pins-and-leaf-tools" => copilot_native_pilot_has_required_pins_and_leaf_tools(fx)
    "global-rule" => global_rule(fx)
    "native-only-writer-scope-guards-ignore-the-bridge-switch" => native_only_writer_scope_guards_ignore_the_bridge_switch(fx)
    "policy-claim-guidance" => policy_claim_guidance(fx)
    "coordinator-headless-lanes-routing" => coordinator_headless_lanes_routing(fx)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "generated-policy-blocks-exist-exactly-once", "delegation-path-matches-bridge-switch",
  "generated-policy-has-distinct-root-and-native-domains", "direct-antigravity-models-require-an-availability-check",
  "orchestrate-uses-the-active-pin-check", "no-old-mcp-registration", "native-subagents-cover-claude-code",
  "native-subagents-cover-codex", "opencode-exception", "devin-native-agents-pin-swe21-variants",
  "copilot-native-pilot-has-required-pins-and-leaf-tools", "global-rule",
  "native-only-writer-scope-guards-ignore-the-bridge-switch", "policy-claim-guidance", "coordinator-headless-lanes-routing",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
