##! Validate workflow and action structures using the composed YAML documents.

use expressions
use model
use rules
use tables
use unicode

const ID = rx"\A[A-Za-z_][A-Za-z0-9_-]*\z"
const MONTHS = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
const DAYS = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]

pure unknown(doc: model.Document, parent: YamlNode, allowed: List[Str], section: Str, suffix: Str = "") -> List[rules.Diagnostic] {
  [rules.report(pair.key, .UnknownKey, f"unknown {section} key '{pair.key.text}'{suffix}")
   for pair in model.pairs(doc, parent) if pair.key.kind == "scalar" and !(pair.key.text in allowed)]
}

pure steps(doc: model.Document, parent: YamlNode, label: Str, composite: Bool) -> List[rules.Diagnostic] {
  var findings: List[rules.Diagnostic] = []
  var seen: List[Str] = []
  for index in range(parent.items.len()) {
    let step = doc[parent.items[index]]
    let here = f"{label} step {index + 1}"
    if step.kind != "mapping" {
      findings = findings.push(rules.report(step, .InvalidType, f"{here} must be a mapping"))
      continue
    }
    if !composite {
      findings = findings + unknown(doc, step, tables.STEP_KEYS, "step", suffix: f" in {here}")
      let id = model.get(doc, step, "id")
      if id.kind != "" {
        if id.kind != "scalar" or !ID.matches(id.text) {
          findings = findings.push(rules.report(id, .InvalidType, f"{here} has invalid id"))
        } else {
          if id.text in seen {
            findings = findings.push(rules.report(id, .DuplicateKey, f"duplicate step id '{id.text}' in {label}"))
          }
          seen = seen.push(id.text)
        }
      }
    }
    let uses = model.get(doc, step, "uses")
    let body = model.get(doc, step, "run")
    if uses.kind == "" and body.kind == "" {
      findings = findings.push(rules.report(step, .MissingKey, f"{here} needs 'uses' or 'run'"))
    } else if uses.kind != "" and body.kind != "" {
      findings = findings.push(rules.report(step, .InvalidType, f"{here} has both 'uses' and 'run'"))
    }
    if !composite and uses.kind != "" and uses.kind != "scalar" {
      findings = findings.push(rules.report(uses, .InvalidUses, f"{here} 'uses' must be a string"))
    }
  }
  findings
}

pure action(doc: model.Document) -> List[rules.Diagnostic] {
  let root = doc[0]
  var findings = unknown(doc, root, tables.ACTION_KEYS, "action")
  let runs = model.get(doc, root, "runs")
  if runs.kind == "" {
    let missing = if root.entries.is_empty() {
      rules.report(model.START, .MissingKey, "action file is missing required key 'runs'")
    } else {
      rules.report(doc[root.entries[0].key], .MissingKey, "action file is missing required key 'runs'")
    }
    return findings.push(missing)
  }
  if runs.kind != "mapping" {
    return findings.push(rules.report(runs, .InvalidType, "'runs' must be a mapping"))
  }
  findings = findings + unknown(doc, runs, tables.RUNS_KEYS, "runs")
  let entries = model.get(doc, runs, "steps")
  if entries.kind == "" { return findings }
  if entries.kind != "sequence" {
    return findings.push(rules.report(entries, .InvalidType, "composite 'runs.steps' must be a sequence"))
  }
  findings + steps(doc, entries, "composite", true)
}

pure cron_value(text: Str, names: List[Str], minimum: Int) -> Int {
  let digits = [unicode.decimal(char) for char in text]
  if !digits.is_empty() and !(-1 in digits) {
    var value = 0
    for digit in digits {
      value = value * 10 + digit
      if value > 59 { return -1 }
    }
    return value
  }
  let upper = text.upper()
  for index in range(names.len()) {
    if names[index] == upper { return index + minimum }
  }
  -1
}

pure cron_field(field: Str, minimum: Int, maximum: Int, names: List[Str]) -> Bool {
  for item in field.split(",") {
    let step = item.split("/")
    if step.len() > 2 { return false }
    if step.len() == 2 {
      let digits = [unicode.decimal(char) for char in step[1]]
      if -1 in digits or [digit for digit in digits if digit > 0].is_empty() { return false }
    }
    if step[0] == "*" { continue }
    let bounds = step[0].split("-")
    if bounds.len() > 2 { return false }
    let start = cron_value(bounds[0], names, minimum)
    let end = if bounds.len() == 2 { cron_value(bounds[1], names, minimum) } else if step.len() == 2 { maximum } else { start }
    if start < minimum or end > maximum or start > end { return false }
  }
  true
}

pure valid_cron(text: Str) -> Bool {
  let fields = [field.text for field in rx"\S+".find(text)]
  fields.len() == 5 and cron_field(fields[0], 0, 59, []) and cron_field(fields[1], 0, 23, []) and
    cron_field(fields[2], 1, 31, []) and cron_field(fields[3], 1, 12, MONTHS) and cron_field(fields[4], 0, 6, DAYS)
}

pure schedule(doc: model.Document, value: YamlNode) -> List[rules.Diagnostic] {
  if value.kind != "sequence" { return [rules.report(value, .InvalidType, "'schedule' must be a list")] }
  var findings: List[rules.Diagnostic] = []
  for item in model.items(doc, value) {
    if item.kind != "mapping" {
      findings = findings.push(rules.report(item, .InvalidType, "'schedule' entries must be mappings with 'cron'"))
      continue
    }
    let cron = model.get(doc, item, "cron")
    if cron.kind == "" {
      findings = findings.push(rules.report(item, .MissingKey, "schedule entry is missing required key 'cron'"))
    } else if cron.kind != "scalar" {
      findings = findings.push(rules.report(cron, .InvalidType, "'cron' must be a string"))
    } else if !valid_cron(cron.text) {
      findings = findings.push(rules.report(cron, .InvalidCron, f"invalid cron expression '{cron.text}'"))
    }
  }
  findings
}

pure event_filters(doc: model.Document, event: Str, entry: YamlNode) -> List[rules.Diagnostic] {
  var findings: List[rules.Diagnostic] = []
  let allowed = tables.filters(event)
  for pair in model.pairs(doc, entry) {
    if pair.key.kind != "scalar" { continue }
    let name = pair.key.text
    if !(name in allowed) {
      findings = findings.push(rules.report(pair.key, .InvalidEventFilter, f"unknown filter '{name}' for event '{event}'"))
    } else if name in tables.PATH_FILTERS or name == "types" {
      if pair.value.kind != "sequence" {
        findings = findings.push(rules.report(pair.value, .InvalidType, f"'{name}' must be a list of strings"))
      } else if name != "types" {
        for value in model.items(doc, pair.value) {
          if value.kind != "scalar" { findings = findings.push(rules.report(value, .InvalidType, f"'{name}' entries must be strings")) }
        }
      }
    }
  }
  findings
}

pure events(doc: model.Document, on: YamlNode) -> List[rules.Diagnostic] {
  var findings: List[rules.Diagnostic] = []
  let entries = if on.kind == "scalar" { [on] } else if on.kind == "sequence" { model.items(doc, on) } else {
    [pair.key for pair in model.pairs(doc, on) if pair.key.kind == "scalar"]
  }
  for event in entries {
    if event.kind != "scalar" {
      findings = findings.push(rules.report(event, .InvalidType, "'on' list entries must be strings"))
    } else if !(event.text in tables.EVENTS) {
      findings = findings.push(rules.report(event, .InvalidEvent, f"unknown trigger event '{event.text}'"))
    }
  }
  for pair in model.pairs(doc, on) {
    let event = pair.key.text
    if pair.key.kind != "scalar" or !(event in tables.EVENTS) { continue }
    if event == "schedule" {
      findings = findings + schedule(doc, pair.value)
    } else if event == "workflow_call" {
      for argument in model.pairs(doc, pair.value) {
        let name = argument.key.text
        if argument.key.kind == "scalar" and name in ["inputs", "outputs", "secrets"] and argument.value.kind != "mapping" {
          findings = findings.push(rules.report(argument.value, .InvalidType, f"'workflow_call.{name}' must be a mapping"))
        }
      }
    } else if event != "workflow_dispatch" {
      findings = findings + event_filters(doc, event, pair.value)
    }
  }
  findings
}

pure permissions(doc: model.Document, value: YamlNode, where: Str) -> List[rules.Diagnostic] {
  if value.kind == "" { return [] }
  if value.kind == "scalar" {
    if value.text in ["read-all", "write-all", "{}"] { return [] }
    return [rules.report(value, .InvalidPermissions, f"invalid permissions value '{value.text}' at {where}")]
  }
  if value.kind != "mapping" {
    return [rules.report(value, .InvalidPermissions, f"'permissions' at {where} must be a mapping or shorthand")]
  }
  var findings: List[rules.Diagnostic] = []
  for pair in model.pairs(doc, value) {
    if pair.key.kind != "scalar" { continue }
    let scope = pair.key.text
    if !(scope in tables.PERMISSION_SCOPES) {
      findings = findings.push(rules.report(pair.key, .InvalidPermissions, f"unknown permission scope '{scope}' at {where}"))
    } else if pair.value.kind != "scalar" or !(pair.value.text in ["read", "write", "none"]) {
      let got = match pair.value.kind {
        "mapping" => "MappingNode"
        "sequence" => "SequenceNode"
        else => pair.value.text
      }
      findings = findings.push(rules.report(pair.value, .InvalidPermissions, f"invalid permission value '{got}' for scope '{scope}' at {where}"))
    }
  }
  findings
}

pure strategy(doc: model.Document, value: YamlNode, label: Str) -> List[rules.Diagnostic] {
  if value.kind == "" { return [] }
  if value.kind != "mapping" {
    return [rules.report(value, .InvalidType, f"{label} 'strategy' must be a mapping")]
  }
  let matrix = model.get(doc, value, "matrix")
  if matrix.kind == "" { return [] }
  if matrix.kind != "mapping" {
    if matrix.kind == "scalar" and expressions.whole(matrix.text) { return [] }
    return [rules.report(matrix, .InvalidMatrix, f"{label} 'strategy.matrix' must be a mapping")]
  }
  var findings: List[rules.Diagnostic] = []
  for pair in model.pairs(doc, matrix) {
    let name = pair.key.text
    if pair.key.kind != "scalar" or !(name in ["include", "exclude"]) { continue }
    if pair.value.kind == "scalar" and expressions.whole(pair.value.text) { continue }
    if pair.value.kind != "sequence" {
      findings = findings.push(rules.report(pair.value, .InvalidMatrix, f"{label} matrix '{name}' must be a list"))
    } else {
      for entry in model.items(doc, pair.value) {
        if entry.kind != "mapping" { findings = findings.push(rules.report(entry, .InvalidMatrix, f"{label} matrix '{name}' entries must be mappings")) }
      }
    }
  }
  findings
}

pure body(doc: model.Document, entry: model.Entry) -> List[rules.Diagnostic] {
  let job = entry.value
  let label = f"job '{entry.key.text}'"
  let uses = model.get(doc, job, "uses")
  let entries = model.get(doc, job, "steps")
  var findings = unknown(doc, job, tables.JOB_KEYS, "job", suffix: f" in {label}")
  if uses.kind != "" {
    if uses.kind != "scalar" { findings = findings.push(rules.report(uses, .InvalidUses, f"{label} 'uses' must be a string")) }
    if entries.kind != "" { findings = findings.push(rules.report(entry.key, .InvalidType, f"{label} has both 'uses' and 'steps'")) }
  } else if entries.kind == "" {
    findings = findings.push(rules.report(entry.key, .MissingKey, f"{label} needs 'steps' or 'uses'"))
  } else if entries.kind != "sequence" {
    findings = findings.push(rules.report(entries, .InvalidType, f"{label} 'steps' must be a sequence"))
  } else if entries.items.is_empty() {
    findings = findings.push(rules.report(entries, .MissingKey, f"{label} has empty 'steps'"))
  } else {
    findings = findings + steps(doc, entries, label, false)
    if model.get(doc, job, "runs-on").kind == "" {
      findings = findings.push(rules.report(entry.key, .MissingKey, f"{label} is missing required key 'runs-on'"))
    }
  }
  findings + strategy(doc, model.get(doc, job, "strategy"), label) +
    permissions(doc, model.get(doc, job, "permissions"), label)
}

type Needs = {ids: List[Str], findings: List[rules.Diagnostic]}
type Visit = {finished: List[Str], stack: List[Str], cycle: List[Str]}

pure needs(doc: model.Document, value: YamlNode, id: Str) -> Needs {
  var ids: List[Str] = []
  var findings: List[rules.Diagnostic] = []
  let label = f"job '{id}'"
  if value.kind == "scalar" {
    if value.text == "" {
      findings = findings.push(rules.report(value, .InvalidNeeds, f"{label} has empty 'needs'"))
    } else {
      ids = [value.text]
    }
  } else if value.kind == "sequence" {
    for item in model.items(doc, value) {
      if item.kind != "scalar" or item.text == "" {
        findings = findings.push(rules.report(item, .InvalidNeeds, f"{label} has non-string 'needs' entry"))
      } else {
        ids = ids.push(item.text)
      }
    }
    if model.unique(ids).len() != ids.len() {
      findings = findings.push(rules.report(value, .InvalidNeeds, f"{label} has duplicate 'needs' entries"))
    }
  } else {
    findings = findings.push(rules.report(value, .InvalidNeeds, f"{label} 'needs' must be a string or list"))
  }
  Needs(ids: ids, findings: findings)
}

pure visit(id: Str, graph: Map[List[Str]], jobs: List[Str], state: Visit) -> Visit {
  var active = Visit(finished: state.finished, stack: state.stack.push(id), cycle: [])
  for dep in graph.get(id) ?? [] {
    if !(dep in jobs) or dep in active.finished { continue }
    if dep in active.stack {
      return Visit(finished: active.finished, stack: active.stack, cycle: active.stack.push(dep))
    }
    active = visit(dep, graph, jobs, active)
    if !active.cycle.is_empty() { return active }
  }
  Visit(finished: active.finished.push(id), stack: active.stack[..-1], cycle: [])
}

pure edges(doc: model.Document, jobs: YamlNode, ids: List[Str], graph: Map[List[Str]]) -> List[rules.Diagnostic] {
  var findings: List[rules.Diagnostic] = []
  for id in ids {
    let key = model.lookup(doc, jobs, id).key
    for dependency in graph.get(id) ?? [] {
      if dependency == id {
        findings = findings.push(rules.report(key, .InvalidNeeds, f"job '{id}' needs itself"))
      } else if !(dependency in ids) {
        findings = findings.push(rules.report(key, .InvalidNeeds, f"job '{id}' needs unknown job '{dependency}'"))
      }
    }
  }
  var state = Visit(finished: [], stack: [], cycle: [])
  for id in ids {
    if id in state.finished or id in state.stack { continue }
    state = visit(id, graph, ids, state)
    if !state.cycle.is_empty() {
      let key = model.lookup(doc, jobs, state.cycle[-1]).key
      let trace = state.cycle.join(separator: " -> ")
      findings = findings.push(rules.report(key, .NeedsCycle, f"circular needs dependency: {trace}"))
    }
  }
  findings
}

pure job_findings(doc: model.Document, jobs: YamlNode) -> List[rules.Diagnostic] {
  var findings: List[rules.Diagnostic] = []
  var ids: List[Str] = []
  var graph: Map[List[Str]] = {}
  for entry in model.pairs(doc, jobs) {
    let id = entry.key.text
    if entry.key.kind != "scalar" { continue }
    if !ID.matches(id) { findings = findings.push(rules.report(entry.key, .InvalidJobId, f"invalid job id '{id}'")) }
    if id in ids {
      findings = findings.push(rules.report(entry.key, .DuplicateKey, f"duplicate job id '{id}'"))
    } else {
      ids = ids.push(id)
    }
    if entry.value.kind != "mapping" {
      findings = findings.push(rules.report(entry.value, .InvalidType, f"job '{id}' must be a mapping"))
      continue
    }
    findings = findings + body(doc, entry)
    let dependencies = model.get(doc, entry.value, "needs")
    if dependencies.kind != "" {
      let parsed = needs(doc, dependencies, id)
      graph = graph.set(id, parsed.ids)
      findings = findings + parsed.findings
    }
  }
  findings + edges(doc, jobs, ids, graph)
}

pure suggestions(doc: model.Document, perms: YamlNode) -> List[rules.Diagnostic] {
  var findings: List[rules.Diagnostic] = []
  if perms.kind == "" {
    findings = findings.push(rules.report(model.START, .SuggestPermissions, "consider setting explicit 'permissions' for the workflow"))
  }
  for entry in model.jobs(doc) {
    let id = entry.key.text
    if perms.kind == "" and model.get(doc, entry.value, "permissions").kind == "" {
      findings = findings.push(rules.report(entry.key, .SuggestPermissions, f"consider setting 'permissions' for job '{id}'"))
    }
    if model.get(doc, entry.value, "timeout-minutes").kind == "" and model.get(doc, entry.value, "uses").kind == "" {
      findings = findings.push(rules.report(entry.key, .SuggestTimeout, f"consider setting 'timeout-minutes' for job '{id}'"))
    }
  }
  findings
}

## Check the document root and workflow or action schemas.
export pure findings(doc: model.Document, is_action: Bool) -> List[rules.Diagnostic] {
  let root = doc[0]
  if root.kind != "mapping" { return [rules.report(model.START, .InvalidType, "document root must be a mapping")] }
  if is_action { return action(doc) }
  let on = model.get(doc, root, "on")
  let jobs = model.get(doc, root, "jobs")
  let perms = model.get(doc, root, "permissions")
  var out = unknown(doc, root, tables.WORKFLOW_KEYS, "top-level")
  if jobs.kind == "" {
    out = out.push(rules.report(model.START, .MissingKey, "workflow is missing required key 'jobs'"))
  } else if jobs.kind != "mapping" {
    out = out.push(rules.report(jobs, .InvalidType, "'jobs' must be a mapping"))
  }
  if on.kind == "" {
    out = out.push(rules.report(model.START, .MissingKey, "workflow is missing required key 'on'"))
  }
  out + events(doc, on) + permissions(doc, perms, "workflow") + job_findings(doc, jobs) + suggestions(doc, perms)
}
