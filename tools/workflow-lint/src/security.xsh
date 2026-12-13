##! Check recognizable credential exposure, excessive permissions, and untrusted workflow interpolation.

use expressions
use model
use rules
use uses

const HIGH_RISK = ["pull_request_target", "workflow_run", "issue_comment"]
const UNTRUSTED = [
  "github.event.pull_request.title", "github.event.pull_request.body", "github.event.issue.title",
  "github.event.issue.body", "github.event.comment.body", "github.event.review.body",
  "github.event.review_comment.body", "github.event.discussion.body", "github.event.head_commit.message",
  "github.event.head_commit.author.name", "github.event.head_commit.author.email", "github.event.commits",
  "github.event.pull_request.head.ref", "github.event.pull_request.head.label", "github.head_ref",
  "github.ref", "github.event.pull_request.head.sha",
  "github.event.workflow_run.head_branch", "github.event.workflow_run.display_title",
  "github.event.workflow_run.head_commit.message", "github.event.workflow_run.head_commit.author.name",
  "github.event.workflow_run.head_commit.author.email", "github.event.workflow_run.head_commit.committer.name",
  "github.event.workflow_run.head_commit.committer.email", "github.event.workflow_run.head_repository.description",
  "github.event.workflow_run.pull_requests.head.ref",
]
const SAFE = [
  "github.event.pull_request.number", "github.event.issue.number", "github.event.pull_request.base.sha",
  "github.sha", "github.run_id", "github.run_number",
]
const CREDENTIAL_KEYS = ["password", "passwd", "token", "secret", "api-key", "client-secret"]
const PLACEHOLDERS = ["", "***", "xxx", "placeholder", "example", "changeme", "redacted"]
const REMOVED_COMMANDS = ["::set-output", "::save-state", "::set-env", "::add-path"]

pure all_steps(doc: model.Document, is_action: Bool) -> List[YamlNode] {
  if is_action { return model.step_mappings(doc, model.get(doc, doc[0], "runs")) }
  var found: List[YamlNode] = []
  for job in model.jobs(doc) { found = found + model.step_mappings(doc, job.value) }
  found
}

pure triggers(doc: model.Document) -> List[Str] {
  let on = model.get(doc, doc[0], "on")
  if on.kind == "scalar" { return [on.text.trim()] }
  if on.kind == "sequence" { return [item.text.trim() for item in model.items(doc, on) if item.kind == "scalar"] }
  model.keys(doc, on)
}

pure write_all(node: YamlNode) -> Bool {
  node.kind == "scalar" and node.text.trim() == "write-all"
}

pure permissions_set(node: YamlNode) -> Bool {
  node.kind != "" and (node.kind != "scalar" or node.text.trim() != "")
}

pure has_write(doc: model.Document, node: YamlNode) -> Bool {
  if write_all(node) { return true }
  for pair in model.pairs(doc, node) {
    if pair.value.kind == "scalar" and pair.value.text.trim() == "write" { return true }
  }
  false
}

pure permissions(doc: model.Document) -> List[rules.Diagnostic] {
  var findings: List[rules.Diagnostic] = []
  let top = model.get(doc, doc[0], "permissions")
  if write_all(top) {
    findings = findings.push(rules.report(top, .ExcessivePermissions,
      "workflow 'permissions: write-all' is provably excessive; scope each job to the minimum (e.g. 'contents: read')"))
  }
  if !permissions_set(top) {
    findings = findings.push(rules.report(model.START, .MissingPermissions,
      "workflow sets no 'permissions'; pin an explicit minimum (e.g. 'permissions: {}' or 'contents: read')"))
  }
  for job in model.jobs(doc) {
    let id = job.key.text
    let node = model.get(doc, job.value, "permissions")
    if write_all(node) {
      findings = findings.push(rules.report(node, .ExcessivePermissions,
        f"job '{id}' has 'permissions: write-all', provably excessive; scope to the minimum needed"))
    }
    if !permissions_set(top) and !permissions_set(node) {
      findings = findings.push(rules.report(job.key, .MissingPermissions,
        f"job '{id}' sets no 'permissions' and the workflow sets none; pin an explicit minimum"))
    }
  }
  findings
}

pure checkout(doc: model.Document, step: YamlNode) -> List[rules.Diagnostic] {
  if uses.step_repository(doc, step) != "actions/checkout" { return [] }
  let persist = model.get(doc, model.get(doc, step, "with"), "persist-credentials")
  if persist.kind != "" and (persist.kind != "scalar" or persist.text.trim().lower() != "true") { return [] }
  let at = if persist.kind == "" { model.get(doc, step, "uses") } else { persist }
  [rules.report(at, .CheckoutCredentials,
    "actions/checkout keeps GITHUB_TOKEN available to later job commands by default; set 'persist-credentials: false' unless later steps need git access (fix only under explicit policy)")]
}

pure boolean(node: expressions.ExprNode) -> Bool {
  node.kind in [expressions.Compare, expressions.Not] or (node.kind == .Call and
    node.text.lower() in ["contains", "startswith", "endswith", "success", "failure", "cancelled", "always"])
}

pure walk(tree: expressions.Expr, root: Int) -> List[Int] {
  var pending = [root]
  var ordered: List[Int] = []
  while !pending.is_empty() {
    let index = pending[0]
    pending = tree.nodes[index].children + pending[1..]
    ordered = ordered.push(index)
  }
  ordered
}

pure dotted(tree: expressions.Expr, index: Int) -> Str {
  [part for part in expressions.chain(tree, index) if !(part in ["<index>", "*"])].join(separator: ".")
}

pure untrusted(inner: Str) -> Str {
  if let Ok(tree) = expressions.parse(inner) {
    if boolean(tree.nodes[tree.root]) { return "" }
    for index in walk(tree, tree.root) {
      if !(tree.nodes[index].kind in [expressions.Property, expressions.Index, expressions.Dereference]) { continue }
      let name = dotted(tree, index)
      let low = name.lower()
      if low in SAFE { continue }
      for prefix in UNTRUSTED {
        if low == prefix or low.starts_with(prefix + ".") or low.starts_with(prefix + "[") or
          (prefix == "github.event.commits" and low.starts_with(prefix)) { return name }
      }
    }
  }
  ""
}

pure secret_context(text: Str) -> Bool {
  let name = text.lower()
  name == "secrets" or name.starts_with("secrets.")
}

pure uses_secret(inner: Str) -> Bool {
  if let Ok(tree) = expressions.parse(inner) {
    if boolean(tree.nodes[tree.root]) { return false }
    for index in walk(tree, tree.root) {
      if tree.nodes[index].kind in [expressions.Property, expressions.Index, expressions.Dereference] and secret_context(dotted(tree, index)) {
        return true
      }
    }
  }
  false
}

pure dumps_secrets(inner: Str) -> Bool {
  if let Ok(tree) = expressions.parse(inner) {
    if boolean(tree.nodes[tree.root]) { return false }
    for index in walk(tree, tree.root) {
      let node = tree.nodes[index]
      if node.kind != .Call or node.text.lower() != "tojson" { continue }
      for child in node.children {
        for argument in walk(tree, child) {
          if tree.nodes[argument].kind in [expressions.IdentifierExpr, expressions.Property, expressions.Index, expressions.Dereference] and
            secret_context(dotted(tree, argument)) {
            return true
          }
        }
      }
    }
  }
  false
}

pure first_untrusted(inners: List[Str]) -> Str {
  for inner in inners {
    let source = untrusted(inner)
    if source != "" { return source }
  }
  ""
}

pure dangerous(doc: model.Document) -> List[rules.Diagnostic] {
  let risky = model.unique([name for name in triggers(doc) if name in HIGH_RISK]) |> sort()
  if risky.is_empty() { return [] }
  let top = model.get(doc, doc[0], "permissions")
  var names: List[Str] = []
  var contexts: List[Str] = []
  for job in model.jobs(doc) {
    let steps = model.step_mappings(doc, job.value)
    let checkouts = [step for step in steps if uses.step_repository(doc, step) == "actions/checkout"]
    if checkouts.is_empty() { continue }
    let local = model.get(doc, job.value, "permissions")
    let write = has_write(doc, if local.kind == "" { top } else { local })
    var untrusted_run = false
    for step in steps {
      if first_untrusted(expressions.inners(model.get(doc, step, "run").text)) != "" {
        untrusted_run = true
        break
      }
    }
    if !write and !untrusted_run { continue }
    names = names.push(job.key.text)
    let risks = (if write { ["write permissions"] } else { [] }) +
      (if untrusted_run { ["untrusted run interpolation"] } else { [] })
    contexts = contexts.push(risks.join(separator: "+"))
  }
  if names.is_empty() { return [] }
  let at = model.lookup(doc, doc[0], "on").key
  let trigger_list = risky.join(separator: ", ")
  let job_list = names.join(separator: ", ")
  let context_list = (model.unique(contexts) |> sort()).join(separator: "; ")
  [rules.report(at, .DangerousTrigger,
    f"high-risk trigger ({trigger_list}) exposes job(s) {job_list} with {context_list} and checkout; review trust and permissions (report only)")]
}

pure shell_commands(text: Str) -> List[Str] {
  var commands: List[Str] = []
  var first = 0
  var quote = ""
  var escaped = false
  for index in range(text.count_chars()) {
    let char = text[index..index + 1]
    if escaped {
      escaped = false
    } else if char == "\\" and quote != "'" {
      escaped = true
    } else if quote != "" {
      if char == quote { quote = "" }
    } else if char in ["'", "\""] {
      quote = char
    } else if char in [";", "&", "|", "\n"] {
      commands = commands.push(text[first..index])
      first = index + 1
    }
  }
  commands.push(text[first..])
}

pure credentials(doc: model.Document, step: YamlNode, script: YamlNode, inners: List[Str]) -> List[rules.Diagnostic] {
  for inner in inners {
    if dumps_secrets(inner) {
      return [rules.report(script, .CredentialExposure,
        "run: dumps secrets via toJSON(secrets); never serialize the whole secrets context (report only)")]
    }
  }
  var findings: List[rules.Diagnostic] = []
  if !inners.is_empty() {
    var logs = false
    var output = false
    for command in shell_commands(script.text) {
      if [inner for inner in expressions.inners(command) if uses_secret(inner)].is_empty() { continue }
      let lowered = command.lower()
      let legacy = "::set-output" in lowered or "::set-env" in lowered
      logs = logs or legacy or rx"\A\s*(?:command\s+)?(?:echo|printf|print)\b".matches(lowered)
      output = output or legacy or rx""">+\s*["']?\$github_(?:output|env|state|path)\b""".matches(lowered)
    }
    if logs or output {
      let why = if output { "writes a secret to a workflow command file" } else { "echoes a secret to logs" }
      findings = findings.push(rules.report(script, .CredentialExposure, f"run: {why}; pass secrets via 'env:' without printing them (report only)"))
    }
  }
  for pair in model.pairs(doc, model.get(doc, step, "with")) {
    let name = pair.key.text
    let value = pair.value.text
    if pair.key.kind != "scalar" or pair.value.kind != "scalar" or
      !(name.trim().lower().replace("_", with: "-") in CREDENTIAL_KEYS) or r"""${{""" in value or
      value.trim().lower() in PLACEHOLDERS or value.trim().count_chars() < 4 { continue }
    let message = f"'with: {name}:' looks like a hard-coded credential; " +
      r"""read it from '${{ secrets.* }}' instead (report only)"""
    findings = findings.push(rules.report(pair.value, .CredentialExposure, message))
  }
  findings
}

## Check all workflow jobs or composite steps for supported security findings.
export pure findings(doc: model.Document, is_action: Bool) -> List[rules.Diagnostic] {
  var out: List[rules.Diagnostic] = []
  if !is_action { out = permissions(doc) + dangerous(doc) }
  for step in all_steps(doc, is_action) {
    out = out + checkout(doc, step)
    let script = model.get(doc, step, "run")
    let inners = expressions.inners(script.text)
    let source = first_untrusted(inners)
    if source != "" {
      out = out.push(rules.report(script, .TemplateInjection,
        f"untrusted context '{source}' flows into 'run:'; interpolation runs before the shell so quoting does not sanitize (report only; reroute through 'env:' instead)"))
    }
    if uses.step_repository(doc, step) == "actions/github-script" {
      let code = model.get(doc, model.get(doc, step, "with"), "script")
      let script_source = first_untrusted(expressions.inners(code.text))
      if script_source != "" {
        out = out.push(rules.report(code, .TemplateInjection,
          f"untrusted context '{script_source}' flows into 'with.script' of actions/github-script; interpolation runs before the script so escaping does not sanitize (report only; reroute through 'env:' and read process.env instead)"))
      }
    }
    out = out + credentials(doc, step, script, inners)
    if ![marker for marker in REMOVED_COMMANDS if marker in script.text].is_empty() {
      out = out.push(rules.report(script, .DeprecatedCommand,
        r"""run: uses a removed workflow command (::set-output/::save-state/::set-env/::add-path); use $GITHUB_OUTPUT/$GITHUB_ENV/$GITHUB_PATH instead (single-line rewrites are fixable)"""))
    }
  }
  out
}
