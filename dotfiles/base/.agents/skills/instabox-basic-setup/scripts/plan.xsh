##! Names-only approval plan for org Secrets and explicit sandbox config copies.

use lib
use content

const ORG_ANY_RX = rx"""^(Org|Sandboxes):"""
const ORG_LINE_RX = rx"""^(Org|Sandboxes): `([^`]*)`$"""
const SELECTOR_RX = rx"""^Selector:"""
const DIGEST_LINE_RX = rx"""^<!-- plan ([0-9a-f]+):"""
const CHECKBOX_ANY_RX = rx"""^\s*(?:[-*+]|[0-9]+[.)])\s*\["""
const PREFIX_RX = rx"""^\s*[-*+]\s*`(?:env|file|files):"""
const CHECKBOX_RX = rx"""^- \[([ xX])\] `([^`]+)`(?: .*)?$"""

type ScanItem = {
  j: lib.J,
  id: Str,
  section: Str,
  kind: Str,
  name: Str?,
  from: Str?,
  path: Str?,
  files: List[lib.J],
  bytes: Int,
  checked: Bool,
  reason: Str?,
  note: Str?
}

type OptResult = {value: Str?, rest: List[Str]}
type Existing = {secret: lib.J, ours: Bool}

proc str_eq_opt(left: Str?, right: Str?) -> Bool {
  if left == null and right == null { return true }
  if left == null or right == null { return false }
  left == right
}

proc item_from_j(value: lib.J) -> ScanItem {
  ScanItem(j: value, id: lib.j_str(lib.j_get(value, "id")) ?? "", section: lib.j_str(lib.j_get(value, "section")) ?? "",
           kind: lib.j_str(lib.j_get(value, "kind")) ?? "", name: lib.j_str(lib.j_get(value, "name")),
           from: lib.j_str(lib.j_get(value, "from")), path: lib.j_str(lib.j_get(value, "path")),
           files: lib.j_array(lib.j_get(value, "files")), bytes: lib.j_int(lib.j_get(value, "bytes")) ?? 0,
           checked: lib.j_truthy(lib.j_get(value, "checked")), reason: lib.j_str(lib.j_get(value, "reason")),
           note: lib.j_str(lib.j_get(value, "note")))
}

proc scan_items(scan: lib.J) -> List[ScanItem] {
  [item_from_j(item) for item in lib.j_array(lib.j_get(scan, "items"))]
}

proc check_context(scan: lib.J, secrets: List[lib.J], org_id: Str) -> Result[Unit, lib.PlanError] {
  let format_ok = (lib.j_int(lib.j_get(scan, "version")) ?? -1) == lib.FORMAT
  let raw_items = lib.j_get(scan, "items")
  if !format_ok or !lib.j_is_array(raw_items) {
    return Err(lib.PlanError.Invalid(message: "scan format changed; run scan.xsh again"))
  }
  for item in lib.j_array(raw_items) {
    match item {
      lib.JObj(_) => {
        if lib.j_is_str(lib.j_get(item, "kind"), "env") {
          let name = lib.j_str(lib.j_get(item, "name"))
          if name == null or !lib.has_token_host(name ?? "") {
            return Err(lib.PlanError.Invalid(message: "scan format changed; run scan.xsh again"))
          }
        }
      }
      else => { return Err(lib.PlanError.Invalid(message: "scan format changed; run scan.xsh again")) }
    }
  }
  if !lib.valid_id(org_id) { return Err(lib.PlanError.Invalid(message: "an explicit org ID is required")) }
  for secret in secrets {
    match secret {
      lib.JObj(_) => {
        if !lib.j_is_str(lib.j_get(secret, "orgId"), org_id) or !lib.j_truthy(lib.j_get(secret, "id"))
          or !lib.j_safe_int(lib.j_get(secret, "version")) {
          return Err(lib.PlanError.Invalid(message: "Secret metadata must belong to the selected org and include IDs and versions"))
        }
      }
      else => {
        return Err(lib.PlanError.Invalid(message: "Secret metadata must belong to the selected org and include IDs and versions"))
      }
    }
  }
  Ok(())
}

proc secret_size(secret: lib.J) -> Int {
  let size = lib.j_get(secret, "size")
  if lib.j_truthy(size) { return lib.j_int(size) ?? 0 }
  0
}

proc plan_digest(scan: lib.J, secrets: List[lib.J], manifest: lib.J, org_id: Str) -> Str {
  let rows = lib.sort_identities([lib.secret_identity(secret) for secret in secrets])
  let own = lib.sort_identities([lib.secret_identity(entry) for entry in lib.manifest_secrets(manifest)
                                 if lib.j_is_str(lib.j_get(entry, "orgId"), org_id)])
  let text = lib.render_compact(lib.jarr([scan, lib.jarr(rows), lib.jarr(own), lib.jstr(org_id)]))
  let digest = hash.sha256(bytes.from_text(text)).hex()
  digest[0..16]
}

proc existing_for(item: ScanItem, secrets: List[lib.J], manifest: lib.J) -> List[Existing] {
  if item.kind != "env" { return [] }
  var out: List[Existing] = []
  for secret in secrets {
    if str_eq_opt(item.name, lib.j_str(lib.j_get(secret, "name"))) {
      let current = secret
      var ours = false
      for entry in lib.manifest_secrets(manifest) {
        if lib.same_secret(entry, current) {
          ours = true
          break
        }
      }
      out += [Existing(secret: current, ours: ours)]
    }
  }
  out
}

proc write_plan(scan: lib.J, secrets: List[lib.J], manifest: lib.J, org_id: Str, sandboxes: List[Str]) -> Result[Str, lib.PlanError] {
  check_context(scan, secrets, org_id)?
  for id in sandboxes {
    if !lib.valid_id(id) or !id.starts_with("m_") {
      return Err(lib.PlanError.Invalid(message: "sandboxes must use stable m_ IDs"))
    }
  }
  var out: List[Str] = ["# instabox basic setup: plan", "",
    "Check `[x]` the items to save or copy. Do not change IDs or delete lines.",
    "Tokens become encrypted org Secrets. A box sees a placeholder; the outbound proxy puts the token into HTTPS headers sent to the hosts listed for each token, and nowhere else.",
    "This run selects them only on the sandbox IDs below; an empty list changes no selection. Existing selections remain in force.",
    "Saved Secrets also become available to other org sandboxes whose selection is all, including future sandboxes.",
    "Replacing an existing Secret affects its other authorized sandboxes. Config files are copied once to the named running sandboxes and may overwrite those paths; they are not Secrets.",
    "", f"Org: `{org_id}`"]
  var unique_sandboxes: List[Str] = []
  for id in sandboxes {
    if id not in unique_sandboxes { unique_sandboxes += [id] }
  }
  let sandbox_text = if unique_sandboxes.len() > 0 { unique_sandboxes.join(separator: ",") } else { "-" }
  out += [f"Sandboxes: `{sandbox_text}`", "",
          f"<!-- plan {plan_digest(scan, secrets, manifest, org_id)}: scan and org metadata; regenerate if either changes -->"]
  let items = scan_items(scan)
  for section_pair in [["tokens", "Tokens"], ["git", "Git config copies"], ["editor", "Editor and terminal config copies"]] {
    let section = section_pair[0]
    out += ["", f"## {section_pair[1]}", ""]
    let rows = [item for item in items if item.section == section]
    if rows.len() == 0 { out += ["_Nothing found._"] }
    for item in rows {
      let existing = existing_for(item, secrets, manifest)
      var other = false
      for entry in existing {
        if !entry.ours { other = true }
      }
      let checked = item.checked and !other and (item.kind == "env" or sandboxes.len() > 0)
      var description = if item.kind == "env" {
        let name = item.name ?? ""
        let from_text = item.from ?? ""
        let hosts_text = lib.token_hosts(name).join(separator: ", ")
        f"{name} from {from_text}, for {hosts_text}"
      } else {
        let path_text = item.path ?? ""
        f"~/{path_text}: {item.files.len()} file(s), {lib.human(item.bytes)}"
      }
      if item.reason != null and !(item.reason ?? "").is_empty() {
        let reason_text = item.reason ?? ""
        description += f"; off by default: {reason_text}"
      }
      if item.note != null and !(item.note ?? "").is_empty() {
        let note_text = item.note ?? ""
        description += f"; {note_text}"
      }
      if other {
        description += "; already in this org, set or changed elsewhere: checking replaces it"
      } else if existing.len() > 0 {
        description += "; replaces the unchanged Secret from your previous run"
      }
      if item.kind == "file" and sandboxes.len() == 0 { description += "; select running sandbox IDs before checking this" }
      let mark = if checked { "x" } else { " " }
      out += [f"- [{mark}] `{item.id}` {description}"]
    }
  }
  out += ["", "## Manual setup", "", "These entries have no checkbox; no credentials are read for them.", ""]
  for entry in lib.j_array(lib.j_get(scan, "manual")) {
    let what = lib.j_str(lib.j_get(entry, "what")) ?? ""
    let why = lib.j_str(lib.j_get(entry, "why")) ?? ""
    let todo = lib.j_str(lib.j_get(entry, "todo")) ?? ""
    out += [f"- {what}: {why}. {todo}"]
  }
  Ok(out.join(separator: "\n") + "\n")
}

proc limit_value(limits: lib.J?, key: Str, fallback: Int) -> Int {
  if limits == null { return fallback }
  let value = lib.j_get(limits ?? lib.JNull, key)
  if lib.j_truthy(value) {
    if let number = lib.j_int(value) { return number }
  }
  fallback
}

proc parse_plan(scan: lib.J, text: Str, secrets: List[lib.J], manifest: lib.J, org_id: Str,
                limits: lib.J?) -> Result[lib.J, lib.PlanError] {
  check_context(scan, secrets, org_id)?
  var errors: List[Str] = []
  let items = scan_items(scan)
  var by_id: Map[ScanItem] = {}
  for item in items { by_id[item.id] = item }
  var states: Map[Bool] = {}
  var plan_org: Str? = null
  var sandboxes: List[Str]? = null
  var digest: Str? = null
  let lines = text.split("\n")
  for index in range(lines.len()) {
    let raw = lines[index]
    let line = if raw.ends_with("\r") { raw[0..raw.count_chars() - 1] } else { raw }
    let n = index + 1
    if ORG_ANY_RX.matches(line) {
      if !ORG_LINE_RX.matches(line) {
        errors += [f"line {n}: invalid Org or Sandboxes line"]
        continue
      }
      let caps = ORG_LINE_RX.captures(line)
      if caps[1] == "Org" {
        if plan_org != null { errors += [f"line {n}: duplicate Org line"] }
        plan_org = caps[2]
      } else {
        if sandboxes != null { errors += [f"line {n}: duplicate Sandboxes line"] }
        let parsed = if caps[2] == "-" { [] } else { [part.trim() for part in caps[2].split(separator: ",")] }
        sandboxes = parsed
        var bad = false
        var seen: List[Str] = []
        for id in parsed {
          if !lib.valid_id(id) or !id.starts_with("m_") { bad = true }
          if id in seen { bad = true }
          seen += [id]
        }
        if bad { errors += [f"line {n}: use distinct stable sandbox IDs, comma-separated, or -"] }
      }
      continue
    }
    if SELECTOR_RX.matches(line) { errors += [f"line {n}: legacy selectors are retired"] }
    if DIGEST_LINE_RX.matches(line) {
      let caps = DIGEST_LINE_RX.captures(line)
      if digest != null { errors += [f"line {n}: duplicate plan fingerprint"] }
      digest = caps[1]
    }
    if !CHECKBOX_ANY_RX.matches(line) and !PREFIX_RX.matches(line) { continue }
    if !CHECKBOX_RX.matches(line) {
      errors += [f"line {n}: not a checkbox line; use - [x] or - [ ] with the original ID"]
      continue
    }
    let caps = CHECKBOX_RX.captures(line)
    let id = caps[2]
    if !(id in by_id) {
      errors += [f"line {n}: unknown id `{id}`"]
      continue
    }
    if id in states { errors += [f"line {n}: `{id}` appears twice"] }
    states[id] = caps[1] != " "
  }
  if !str_eq_opt(plan_org, org_id) {
    errors += ["Org must match the metadata used to write this plan; regenerate for another org"]
  }
  if sandboxes == null {
    errors += ["Sandboxes line is required; use - to save Secrets without adding sandbox grants"]
  }
  if !str_eq_opt(digest, plan_digest(scan, secrets, manifest, org_id)) {
    errors += ["different scan or org Secret state; scan, list Secrets and write a new plan"]
  }
  for item in items {
    if !(item.id in states) { errors += [f"`{item.id}` is missing from the plan"] }
  }
  if errors.len() > 0 { return Err(lib.PlanError.Invalid(message: errors.join(separator: "\n"))) }
  let chosen_sandboxes = sandboxes ?? []
  let picked = [item for item in items if states.get(item.id) ?? false]
  var selected: List[lib.J] = []
  let scan_home = lib.j_str(lib.j_get(scan, "home"))
  for item in picked {
    var selected_item = lib.j_remove(item.j, "checked")
    if item.kind == "env" {
      var found = false
      for secret in secrets {
        if str_eq_opt(item.name, lib.j_str(lib.j_get(secret, "name"))) {
          selected_item = lib.j_set(selected_item, "expected", lib.secret_identity(secret))
          found = true
          break
        }
      }
      if !found { selected_item = lib.j_set(selected_item, "expected", lib.JNull) }
    } else {
      if chosen_sandboxes.len() == 0 {
        errors += [f"`{item.id}`: config copying requires explicit running sandbox IDs"]
      }
      var new_files: List[lib.J] = []
      var total_bytes = 0
      for file in item.files {
        let path = lib.j_str(lib.j_get(file, "path")) ?? ""
        if !lib.config_path_ok(path) { errors += [f"`{item.id}`: invalid config path"] }
        let source = lib.j_str(lib.j_get(file, "src")) ?? ""
        let transform = lib.j_str(lib.j_get(file, "transform")) ?? "text"
        let original_bytes = lib.j_int(lib.j_get(file, "bytes")) ?? 0
        let reference = lib.FileRef(path: path, src: source, transform: transform, bytes: original_bytes)
        let transformed = content.file_content(reference, home: scan_home)
        var bytes = 0
        if transformed.error != null {
          let detail = transformed.error ?? ""
          errors += [f"`{item.id}`: {detail}"]
        } else {
          bytes = transformed.text.byte_len()
        }
        if bytes > lib.FILE_MAX_VALUE { errors += [f"`{item.id}`: file exceeds the config-copy limit of 64 KiB"] }
        new_files += [lib.j_set(file, "bytes", lib.jint(bytes))]
        total_bytes += bytes
      }
      selected_item = lib.j_set(selected_item, "files", lib.jarr(new_files))
      selected_item = lib.j_set(selected_item, "bytes", lib.jint(total_bytes))
    }
    selected += [selected_item]
  }
  if errors.len() > 0 { return Err(lib.PlanError.Invalid(message: errors.join(separator: "\n"))) }
  let tokens = [item for item in selected if lib.j_is_str(lib.j_get(item, "kind"), "env")]
  var token_names: List[Str] = []
  for token in tokens {
    if let name = lib.j_str(lib.j_get(token, "name")) { token_names += [name] }
  }
  let staying = [secret for secret in secrets if !((lib.j_str(lib.j_get(secret, "name")) ?? "") in token_names)]
  let max_items = limit_value(limits, "maxItems", lib.SECRET_MAX_ITEMS)
  let max_bytes = limit_value(limits, "maxBytes", lib.SECRET_MAX_TOTAL)
  var staying_bytes = 0
  for secret in staying { staying_bytes += secret_size(secret) }
  let totals_items = staying.len() + tokens.len()
  if totals_items > max_items or staying_bytes > max_bytes {
    let first = f"over the org Secret limits: {totals_items} items of {max_items}; {lib.human(staying_bytes)} of {lib.human(max_bytes)} already staying (selected values measured before push)"
    let second = "Uncheck tokens or remove unused org Secrets; config files do not consume Secret quota."
    return Err(lib.PlanError.Quota(message: first + "\n" + second))
  }
  var file_bytes = 0
  for item in selected {
    if lib.j_is_str(lib.j_get(item, "kind"), "file") { file_bytes += lib.j_int(lib.j_get(item, "bytes")) ?? 0 }
  }
  if file_bytes > lib.FILE_MAX_TOTAL {
    return Err(lib.PlanError.Quota(message: "config copies exceed 512 KiB; uncheck files or transfer them separately"))
  }
  var skipped: List[lib.J] = []
  for item in items {
    if !(states.get(item.id) ?? false) { skipped += [lib.jstr(item.id)] }
  }
  var leftover: List[lib.J] = []
  for entry in lib.manifest_secrets(manifest) {
    if !lib.j_is_str(lib.j_get(entry, "orgId"), org_id) { continue }
    let name = lib.j_str(lib.j_get(entry, "name"))
    if name != null and (name ?? "") in token_names { continue }
    var matched = false
    for secret in secrets {
      if lib.same_secret(entry, secret) {
        matched = true
        break
      }
    }
    if !matched { continue }
    let name_value = lib.j_get(entry, "name")
    leftover += [if name_value != null { name_value } else { lib.JNull }]
  }
  let totals = lib.jobj([lib.field("items", lib.jint(totals_items)), lib.field("maxItems", lib.jint(max_items)),
                         lib.field("stayingBytes", lib.jint(staying_bytes)), lib.field("maxBytes", lib.jint(max_bytes))])
  let manual_value = lib.j_get(scan, "manual") ?? lib.jarr([])
  let home_value = lib.j_get(scan, "home") ?? lib.JNull
  Ok(lib.jobj([lib.field("version", lib.jint(lib.FORMAT)), lib.field("home", home_value),
               lib.field("orgId", lib.jstr(org_id)),
               lib.field("sandboxes", lib.jarr([lib.jstr(id) for id in chosen_sandboxes])),
               lib.field("items", lib.jarr(selected)), lib.field("manual", manual_value),
               lib.field("skipped", lib.jarr(skipped)), lib.field("leftover", lib.jarr(leftover)),
               lib.field("secrets", totals), lib.field("fileBytes", lib.jint(file_bytes))]))
}

proc take_opt(words: List[Str], name: Str) -> OptResult {
  var index = -1
  for position in range(words.len()) {
    if words[position] == name {
      index = position
      break
    }
  }
  if index < 0 { return OptResult(value: null, rest: words) }
  let value = if index + 1 < words.len() { words[index + 1] } else { null }
  let end = if index + 2 <= words.len() { index + 2 } else { words.len() }
  OptResult(value: value, rest: words[0..index] + words[end..words.len()])
}

proc output_text(text: Str) -> Int {
  match io.write_stdout(text) {
    Ok(_) => 0
    Err(failure) => {
      eprint f"{failure.message}"
      1
    }
  }
}

proc main() -> Int {
  var words = args
  var command = ""
  if words.len() > 0 {
    command = words[0]
    words = words[1..words.len()]
  }
  let scan_opt = take_opt(words, "--scan")
  words = scan_opt.rest
  let secrets_opt = take_opt(words, "--secrets")
  words = secrets_opt.rest
  let org_opt = take_opt(words, "--org")
  words = org_opt.rest
  let manifest_opt = take_opt(words, "--manifest")
  words = manifest_opt.rest
  let manifest_spelling = if manifest_opt.value != null and !(manifest_opt.value ?? "").is_empty() {
    manifest_opt.value ?? ""
  } else {
    lib.manifest_path().display()
  }
  let manifest = lib.read_manifest(Path(manifest_spelling))
  let scan_file = scan_opt.value ?? ""
  let secrets_file = secrets_opt.value ?? ""
  let org_id = org_opt.value ?? ""
  if scan_file.is_empty() or secrets_file.is_empty() or org_id.is_empty() {
    eprint "use --scan scan.json --secrets secrets.json --org ORG_ID"
    return 1
  }
  let scan_text = match Path(scan_file).read_text() {
    Ok(found) => found
    Err(failure) => {
      eprint f"{failure.message}"
      return 1
    }
  }
  let scan = match lib.parse_ordered(scan_text) {
    Ok(value) => value
    Err(failure) => {
      eprint f"{failure.message}"
      return 1
    }
  }
  let secrets_text = match Path(secrets_file).read_text() {
    Ok(found) => found
    Err(failure) => {
      eprint f"{failure.message}"
      return 1
    }
  }
  let secrets_root = match lib.parse_ordered(secrets_text) {
    Ok(value) => value
    Err(failure) => {
      eprint f"{failure.message}"
      return 1
    }
  }
  let items_value = lib.j_get(secrets_root, "items")
  if !lib.j_is_array(items_value) {
    eprint "metadata must be instabox secrets ls --json output"
    return 1
  }
  let secrets = lib.j_array(items_value)
  if command == "write" {
    var sandboxes: List[Str] = []
    var again = true
    while again {
      let taken = take_opt(words, "--sandbox")
      words = taken.rest
      if taken.value != null {
        sandboxes += [taken.value ?? ""]
      } else {
        again = false
      }
    }
    if words.len() > 0 {
      eprint "unknown write arguments"
      return 1
    }
    match write_plan(scan, secrets, manifest, org_id, sandboxes) {
      Ok(plan_text) => {
        return output_text(plan_text)
      }
      Err(failure) => {
        eprint f"{failure.message}"
        return if failure is lib.PlanError.Quota { 3 } else { 1 }
      }
    }
  } else if command == "parse" {
    let limits_opt = take_opt(words, "--limits")
    words = limits_opt.rest
    var limits: lib.J = lib.jobj([])
    if limits_opt.value != null and !(limits_opt.value ?? "").is_empty() {
      let limits_path = limits_opt.value ?? ""
      let limits_text = match Path(limits_path).read_text() {
        Ok(found) => found
        Err(failure) => {
          eprint f"{failure.message}"
          return 1
        }
      }
      limits = match lib.parse_ordered(limits_text) {
        Ok(value) => value
        Err(failure) => {
          eprint f"{failure.message}"
          return 1
        }
      }
    }
    if words.len() != 1 {
      eprint "parse requires one plan.md path"
      return 1
    }
    let plan_text = match Path(words[0]).read_text() {
      Ok(found) => found
      Err(failure) => {
        eprint f"{failure.message}"
        return 1
      }
    }
    match parse_plan(scan, plan_text, secrets, manifest, org_id, limits) {
      Ok(selection) => {
        return output_text(lib.render_pretty(selection) + "\n")
      }
      Err(failure) => {
        eprint f"{failure.message}"
        return if failure is lib.PlanError.Quota { 3 } else { 1 }
      }
    }
  } else {
    eprint "command must be write or parse"
    return 1
  }
}

if lib.is_main(module.path()) { exit main() }
