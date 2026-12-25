##! Save reviewed org Secrets, select them for named sandboxes, and copy config files.
##!
##! Credential values stay in memory and CLI standard input, never in outputs or files.

use lib
use content

const NAME_RX = rx"""^[A-Za-z_][A-Za-z0-9_]*$"""
const Z_RC_RX = rx"""/\.z[^/]*$"""

type Target = {box: lib.J, id: Str}
type Prepared = {secrets: List[lib.J], targets: List[Target]}
type Token = {name: Str, hosts: List[Str], value: Str}
type PreparedFile = {path: Str, text: Str}
type Totals = {items: Int, maxItems: Int, bytes: Int, maxBytes: Int}
type PushOutcome = {ok: Bool, code: Int, hasTotals: Bool, totalsItems: Int, totalsMaxItems: Int, totalsBytes: Int,
                    totalsMaxBytes: Int}
type ReadValue = {value: Str?, error: Str?}
type TargetOutcome = {manifest: lib.J, error: Str?}

proc j_strict_eq_opt(left: lib.J?, right: lib.J?) -> Bool {
  if left == null and right == null { return true }
  if left == null or right == null { return false }
  match left {
    lib.JNull => {
      match right {
        lib.JNull => true
        else => false
      }
    }
    lib.JBool(a) => {
      match right {
        lib.JBool(b) => a == b
        else => false
      }
    }
    lib.JInt(a) => {
      match right {
        lib.JInt(b) => a == b
        else => false
      }
    }
    lib.JStr(a) => {
      match right {
        lib.JStr(b) => a == b
        else => false
      }
    }
    else => false
  }
}

proc selection_items(selection: lib.J) -> List[lib.J] {
  lib.j_array(lib.j_get(selection, "items"))
}

proc has_item_kind(items: List[lib.J], kind: Str) -> Bool {
  for item in items {
    if lib.j_is_str(lib.j_get(item, "kind"), kind) { return true }
  }
  false
}

proc source_valid(item: lib.J, home: Str) -> Bool {
  let source = lib.j_get(item, "source")
  if source == null or !lib.j_truthy(source) { return false }
  let src = source ?? lib.JNull
  if lib.j_is_str(lib.j_get(src, "type"), "cmd") {
    let expected = ["gh", "auth", "token", "--hostname", "github.com"]
    let argv = lib.j_get(src, "argv")
    if !lib.j_is_array(argv) { return false }
    let words = lib.j_array(argv)
    if words.len() != expected.len() { return false }
    for index in range(expected.len()) {
      if !lib.j_is_str(words[index], expected[index]) { return false }
    }
    return true
  }
  if !j_strict_eq_opt(lib.j_get(src, "name"), lib.j_get(item, "name")) { return false }
  let kind = lib.j_str(lib.j_get(src, "type"))
  if kind == "env" { return true }
  if kind != "rc" { return false }
  let file = lib.j_str(lib.j_get(src, "file"))
  if file == null { return false }
  let file_text = file ?? ""
  for name in lib.SHELL_RC {
    if lib.join_path(home, name).display() == file_text { return true }
  }
  false
}

proc check_selection(selection: lib.J) -> Result[Unit, Error] {
  let version_ok = (lib.j_int(lib.j_get(selection, "version")) ?? -1) == lib.FORMAT
  if !version_ok or lib.j_get(selection, "selector") != null {
    fail "this selection was approved in an older format; scan and approve a new org Secret plan"
  }
  let org_id = lib.j_str(lib.j_get(selection, "orgId"))
  let sandboxes_value = lib.j_get(selection, "sandboxes")
  let home = lib.j_str(lib.j_get(selection, "home"))
  var sandboxes_ok = org_id != null and lib.valid_id(org_id ?? "") and lib.j_is_array(sandboxes_value)
  var sandbox_ids: List[Str] = []
  if sandboxes_ok {
    for entry in lib.j_array(sandboxes_value) {
      let id = lib.j_str(entry)
      if id == null or !lib.valid_id(id ?? "") or !(id ?? "").starts_with("m_") {
        sandboxes_ok = false
        break
      }
      sandbox_ids += [id ?? ""]
    }
    if sandboxes_ok and lib.unique_sorted(sandbox_ids).len() != sandbox_ids.len() { sandboxes_ok = false }
  }
  if !sandboxes_ok { fail "an explicit org ID and distinct sandbox IDs are required" }
  let items_value = lib.j_get(selection, "items")
  if !lib.j_is_array(items_value) or home == null { fail "invalid selection" }
  let home_text = home ?? ""
  let items = lib.j_array(items_value)
  var ids: List[Str] = []
  var names: List[Str] = []
  var paths: List[Str] = []
  for item in items {
    let id_value = lib.j_get(item, "id")
    let id_key = if id_value != null { lib.render_compact(id_value) } else { "undefined" }
    if id_key in ids { fail "duplicate selection ID" }
    ids += [id_key]
    let kind = lib.j_str(lib.j_get(item, "kind"))
    if kind == "env" {
      let name = lib.j_str(lib.j_get(item, "name")) ?? ""
      if !lib.has_token_host(name) or !lib.secret_name_ok(name) or name in names or !source_valid(item, home_text)
        or lib.j_get(item, "expected") == null {
        fail "invalid Secret selection or source"
      }
      names += [name]
    } else if kind == "file" {
      if sandbox_ids.len() == 0 or !lib.j_is_array(lib.j_get(item, "files")) {
        fail "config copying needs explicit sandbox IDs"
      }
      for file in lib.j_array(lib.j_get(item, "files")) {
        let path = lib.j_str(lib.j_get(file, "path"))
        let transform = lib.j_str(lib.j_get(file, "transform"))
        let transform_ok = transform == "text" or transform == "raw" or transform == "gitconfig"
        if path == null or !lib.config_path_ok(path ?? "") or (path ?? "") in paths or !transform_ok {
          fail "invalid or duplicate config target"
        }
        paths += [path ?? ""]
      }
    } else {
      fail "unknown selection kind"
    }
  }
  Ok()
}

proc first_words(args: List[Str]) -> Str {
  if args.len() == 0 { return "" }
  if args.len() == 1 { return args[0] }
  args[0] + " " + args[1]
}

proc cli_json(instabox: Str, words: List[Str]) -> Result[lib.J, Error] {
  let argv = [instabox] + words + ["--json"]
  let response = lib.run_command(argv)
  if !response.ok {
    let label = first_words(words)
    fail f"{label} failed; check sign-in, permissions and the selected org/sandbox"
  }
  match lib.parse_ordered(response.stdout) {
    Ok(value) => Ok(value)
    Err(_) => {
      fail "CLI returned invalid metadata; update the CLI and retry"
    }
  }
}

proc secret_size(secret: lib.J) -> Int {
  let size = lib.j_get(secret, "size")
  if lib.j_truthy(size) { return lib.j_int(size) ?? 0 }
  0
}

proc prepare(selection: lib.J, instabox: Str) -> Result[Prepared, Error] {
  check_selection(selection)?
  let org_id = lib.j_str(lib.j_get(selection, "orgId")) ?? ""
  let items = selection_items(selection)
  let has_env = has_item_kind(items, "env")
  let has_file = has_item_kind(items, "file")
  if !(env.get("INSTABOX_API_KEY") ?? "").is_empty() and has_env {
    fail "saving Secret values requires a signed-in org owner/admin session, not an API key"
  }
  let org = cli_json(instabox, ["org", "get", org_id])?
  if !lib.j_is_str(lib.j_get(org, "id"), org_id) { fail "use the stable org ID, not a name" }
  let role = lib.j_str(lib.j_get(org, "role")) ?? ""
  if has_env and role != "owner" and role != "admin" { fail "saving Secrets requires an org owner/admin sign-in" }
  let catalog = cli_json(instabox, ["secrets", "ls", "--org", org_id])?
  let secrets_value = lib.j_get(catalog, "items")
  if !lib.j_is_array(secrets_value) { fail "Secret catalog belongs to another org" }
  let secrets = lib.j_array(secrets_value)
  for secret in secrets {
    if !lib.j_is_str(lib.j_get(secret, "orgId"), org_id) { fail "Secret catalog belongs to another org" }
  }
  for item in items {
    if !lib.j_is_str(lib.j_get(item, "kind"), "env") { continue }
    let name = lib.j_str(lib.j_get(item, "name")) ?? ""
    var current: lib.J? = null
    for secret in secrets {
      if lib.j_is_str(lib.j_get(secret, "name"), name) {
        current = secret
        break
      }
    }
    let expected = lib.j_get(item, "expected")
    if lib.j_truthy(expected) {
      if current == null or !lib.same_secret(expected, current) {
        fail f"{name} changed since the plan; regenerate and review before replacing it"
      }
    } else if current != null {
      fail f"{name} changed since the plan; regenerate and review before replacing it"
    }
  }
  var targets: List[Target] = []
  for entry in lib.j_array(lib.j_get(selection, "sandboxes")) {
    let id = lib.j_str(entry) ?? ""
    let box = cli_json(instabox, ["get", id])?
    if !lib.j_is_str(lib.j_get(box, "id"), id) or !lib.j_is_str(lib.j_get(box, "orgId"), org_id) {
      fail "target sandbox does not belong to the selected org"
    }
    if has_file and !lib.j_is_str(lib.j_get(box, "state"), "running") {
      fail f"{id}: start the sandbox before copying config files"
    }
    let current_selection = cli_json(instabox, ["secrets", "show", id])?
    let selected = lib.j_get(current_selection, "secrets")
    if !lib.j_is_str(selected, "all") and !lib.j_is_array(selected) {
      fail "sandbox returned invalid Secret selections"
    }
    targets += [Target(box: box, id: id)]
  }
  Ok(Prepared(secrets: secrets, targets: targets))
}

proc read_rc(file: Str, names: List[Str]) -> Map[Str] {
  var got: Map[Str] = {}
  let zsh = Z_RC_RX.matches(file) and lib.run_command(["zsh", "-c", "true"]).ok
  let shell = if zsh { "zsh" } else { "bash" }
  for interactive in [false, true] {
    var want: List[Str] = []
    for name in names {
      if NAME_RX.matches(name) and !(name in got) { want += [name] }
    }
    if want.len() == 0 { break }
    var flags: List[Str] = []
    if interactive {
      flags = if zsh { ["-f", "-i"] } else { ["--norc", "--noprofile", "-i"] }
    }
    var expressions: List[Str] = []
    let expression_open = "\"" + "$" + "{"
    for name in want { expressions += [expression_open + name + "-}\""] }
    let script = ". \"$1\" >/dev/null 2>&1 </dev/null; printf '%s\\0' " + expressions.join(separator: " ")
    let argv = [shell] + flags + ["-c", script, "instabox-basic-setup", file]
    let result = lib.run_command(argv)
    let values = result.stdout.split("\u{0}")
    for index in range(want.len()) {
      if index < values.len() and !values[index].is_empty() { got[want[index]] = values[index] }
    }
  }
  got
}

proc read_value(source: lib.J, rc_values: Map[Map[Str]]) -> ReadValue {
  let kind = lib.j_str(lib.j_get(source, "type")) ?? ""
  if kind == "env" {
    let name = lib.j_str(lib.j_get(source, "name")) ?? ""
    let value = env.get(name) ?? ""
    if !value.is_empty() { return ReadValue(value: value, error: null) }
    return ReadValue(value: null, error: f"{name} is not set in this environment")
  }
  if kind == "rc" {
    let name = lib.j_str(lib.j_get(source, "name")) ?? ""
    if !NAME_RX.matches(name) { return ReadValue(value: null, error: "bad name") }
    let file = lib.j_str(lib.j_get(source, "file")) ?? ""
    let values = match rc_values.get(file) {
      Ok(found) => found
      Err(_) => read_rc(file, [name])
    }
    let found = values.get(name) ?? ""
    if !found.is_empty() { return ReadValue(value: found, error: null) }
    let fallback = env.get(name) ?? ""
    if !fallback.is_empty() { return ReadValue(value: fallback, error: null) }
    return ReadValue(value: null, error: f"{name} is not set after sourcing {file} (also tried as an interactive shell), nor in this environment")
  }
  if kind == "cmd" {
    var argv: List[Str] = []
    for word in lib.j_array(lib.j_get(source, "argv")) { argv += [lib.j_str(word) ?? ""] }
    let result = lib.run_command(argv)
    let stdout = result.stdout
    let value = if stdout.ends_with("\n") { stdout[0..stdout.count_chars() - 1] } else { stdout }
    if result.ok and !value.is_empty() { return ReadValue(value: value, error: null) }
    let status_text = if result.status == null { "null" } else { f"{result.status ?? 0}" }
    let argv_text = argv.join(separator: " ")
    return ReadValue(value: null, error: f"`{argv_text}` failed (exit {status_text})")
  }
  let source_kind = lib.j_str(lib.j_get(source, "type")) ?? "undefined"
  ReadValue(value: null, error: f"unknown source {source_kind}")
}

proc invalid_value(value: Str) -> Bool {
  for ch in value {
    let code = ch.byte_at(0) ?? 255
    if code < 9 or (code >= 10 and code < 32) or code == 127 { return true }
  }
  false
}

proc file_ref_from_j(value: lib.J) -> lib.FileRef {
  lib.FileRef(path: lib.j_str(lib.j_get(value, "path")) ?? "", src: lib.j_str(lib.j_get(value, "src")) ?? "",
              transform: lib.j_str(lib.j_get(value, "transform")) ?? "text",
              bytes: lib.j_int(lib.j_get(value, "bytes")) ?? 0)
}

proc replace_manifest_secret(manifest: lib.J, org_id: Str, name: Str, saved: lib.J) -> lib.J {
  var kept: List[lib.J] = []
  for entry in lib.manifest_secrets(manifest) {
    let same_org = lib.j_is_str(lib.j_get(entry, "orgId"), org_id)
    let same_name = lib.j_is_str(lib.j_get(entry, "name"), name)
    if same_org and same_name { continue }
    kept += [entry]
  }
  kept += [lib.secret_identity(saved)]
  lib.j_set(manifest, "secrets", lib.jarr(kept))
}

proc add_manifest_file(manifest: lib.J, sandbox_id: Str, path: Str) -> lib.J {
  let entries = lib.manifest_files(manifest)
  for entry in entries {
    if lib.j_is_str(lib.j_get(entry, "sandboxId"), sandbox_id) and lib.j_is_str(lib.j_get(entry, "path"), path) {
      return manifest
    }
  }
  let record = lib.jobj([lib.field("sandboxId", lib.jstr(sandbox_id)), lib.field("path", lib.jstr(path))])
  lib.j_set(manifest, "files", lib.jarr(entries + [record]))
}

proc ensure_private_parent(directory: Path) -> Result[Unit, Error] {
  var missing: List[Path] = []
  var cursor = directory
  while true {
    match cursor.exists() {
      Ok(found) => {
        if found { break }
      }
      Err(_) => {}
    }
    missing = [cursor] + missing
    let parent = cursor.parent()
    if parent == cursor { break }
    cursor = parent
  }
  let umask = fs.umask() ?? 0
  let mode = 0o700.clear_bits(umask)
  if missing.len() > 0 {
    for entry in missing {
      entry.mkdir(parents: false)?
      entry.chmod(mode)?
    }
  }
  Ok()
}

proc save_manifest(path: Path, manifest: lib.J) -> Result[Unit, Error] {
  let parent = path.parent()
  ensure_private_parent(parent)?
  let suffix = match random.secure_bytes(8) {
    Ok(data) => data.hex()
    Err(_) => ""
  }
  let temporary = Path(path.display() + "." + suffix + ".tmp")
  let umask = fs.umask() ?? 0
  let mode = 0o600.clear_bits(umask)
  temporary.write_new(lib.render_pretty(manifest) + "\n")?
  temporary.chmod(mode)?
  temporary.rename(to: path, overwrite: true)
}

proc token_hosts_match(saved: lib.J, hosts: List[Str]) -> Bool {
  var raw = lib.j_get(saved, "hosts")
  if raw != null and !lib.j_truthy(raw) { raw = lib.JNull }
  if !lib.j_is_array(raw) { return false }
  var got: List[Str] = []
  for entry in lib.j_array(raw) {
    let host = lib.j_str(entry)
    if host == null { return false }
    got += [host ?? ""]
  }
  lib.unique_sorted(got) == lib.unique_sorted(hosts)
}

proc quote(text: Str) -> Str {
  "'" + text.replace("'", with: "'\"'\"'") + "'"
}

proc fail_outcome(message: Str, code: Int = 1, has_totals: Bool = false, totals: Totals? = null) -> PushOutcome {
  print $message
  let values = if totals != null { totals } else { Totals(items: 0, maxItems: 0, bytes: 0, maxBytes: 0) }
  PushOutcome(ok: false, code: code, hasTotals: has_totals, totalsItems: values.items, totalsMaxItems: values.maxItems,
              totalsBytes: values.bytes, totalsMaxBytes: values.maxBytes)
}

proc refresh_target(instabox: Str, box_id: Str, tokens: List[Token], box: lib.J) -> Result[Unit, Error] {
  let current = cli_json(instabox, ["secrets", "show", box_id])?
  let selected = lib.j_get(current, "secrets")
  if !lib.j_is_str(selected, "all") {
    if !lib.j_is_array(selected) { fail "sandbox returned invalid Secret selections" }
    var names: List[Str] = []
    for entry in lib.j_array(selected) { names += [lib.j_str(entry) ?? ""] }
    for token in tokens { names += [token.name] }
    let merged = lib.unique_sorted(names)
    let payload = lib.render_compact(lib.jarr([lib.jstr(name) for name in merged]))
    let _ = cli_json(instabox, ["secrets", "select", box_id, "--secrets", payload])?
  }
  if lib.j_is_str(lib.j_get(box, "state"), "running") {
    let refreshed = cli_json(instabox, ["secrets", "push", box_id])?
    let guest = lib.j_get(refreshed, "guest") ?? lib.JNull
    if !lib.j_is_str(lib.j_get(guest, "state"), "applied") {
      fail "the box has not applied the Secret selection; inspect secrets show and retry"
    }
  }
  Ok()
}

proc configure_target(instabox: Str, target: Target, tokens: List[Token], files: List[PreparedFile], file_input: Str,
                      install: Str, manifest: lib.J) -> TargetOutcome {
  var current_manifest = manifest
  if tokens.len() > 0 {
    match refresh_target(instabox, target.id, tokens, target.box) {
      Ok(_) => {}
      Err(failure) => { return TargetOutcome(manifest: current_manifest, error: failure.message) }
    }
  }
  if files.len() > 0 {
    let command = "python3 -c " + quote(install)
    let args = [instabox, "exec", target.id, "--stdin", "--", command]
    let response = lib.run_command(args, input: bytes.from_text(file_input))
    let marker = "INSTABOX-BASIC-SETUP "
    let pieces = response.stdout.split(marker)
    var copied_valid = pieces.len() > 1
    var copied: List[lib.J] = []
    if copied_valid {
      let tail = pieces[pieces.len() - 1].split("\n")[0]
      match lib.parse_ordered(tail) {
        Ok(parsed) => {
          let files_value = lib.j_get(parsed, "files")
          if !lib.j_is_array(files_value) {
            copied_valid = false
          } else {
            copied = lib.j_array(files_value)
          }
        }
        Err(_) => { copied_valid = false }
      }
    }
    if copied_valid {
      if copied.len() != files.len() {
        copied_valid = false
      } else {
        var paths: List[Str] = []
        for entry in copied {
          let path = lib.j_str(lib.j_get(entry, "path"))
          let status = lib.j_str(lib.j_get(entry, "status"))
          if path == null or status == null {
            copied_valid = false
            break
          }
          let path_text = path ?? ""
          if path_text in paths {
            copied_valid = false
            break
          }
          paths += [path_text]
          var wanted = false
          for want in files {
            if want.path == path_text { wanted = true }
          }
          if !wanted or (status != "written" and status != "failed") {
            copied_valid = false
            break
          }
        }
      }
    }
    if !copied_valid {
      return TargetOutcome(manifest: current_manifest, error: "config copy returned no valid outcome")
    }
    var any_failed = !response.ok
    for entry in copied {
      let path = lib.j_str(lib.j_get(entry, "path")) ?? ""
      let status = lib.j_str(lib.j_get(entry, "status")) ?? ""
      print (f"{status} {target.id}: ~/{path}")
      if status == "written" { current_manifest = add_manifest_file(current_manifest, target.id, path) }
      if status != "written" { any_failed = true }
    }
    if any_failed {
      return TargetOutcome(manifest: current_manifest, error: "some config files could not be copied (check existing paths and symlinks)")
    }
  }
  TargetOutcome(manifest: current_manifest, error: null)
}

proc run_push(selection: lib.J, instabox: Str, dry_run: Bool, manifest_path: Path, install: Str) -> PushOutcome {
  var prepared = match prepare(selection, instabox) {
    Ok(value) => value
    Err(failure) => { return fail_outcome(failure.message, 1) }
  }
  let org_id = lib.j_str(lib.j_get(selection, "orgId")) ?? ""
  let items = selection_items(selection)
  var max_items = lib.SECRET_MAX_ITEMS
  var max_bytes = lib.SECRET_MAX_TOTAL
  match cli_json(instabox, ["usage"]) {
    Ok(usage) => {
      let limits_holder = lib.j_get(usage, "limits") ?? lib.JNull
      let vault = lib.j_get(limits_holder, "vault")
      if vault != null {
        let max_items_value = lib.j_get(vault, "maxItems")
        if lib.j_truthy(max_items_value) {
          if let number = lib.j_int(max_items_value) { max_items = number }
        }
        let max_bytes_value = lib.j_get(vault, "maxBytes")
        if lib.j_truthy(max_bytes_value) {
          if let number = lib.j_int(max_bytes_value) { max_bytes = number }
        }
      }
    }
    Err(_) => { return fail_outcome("could not read Secret limits; nothing written", 1) }
  }
  var rc_names: Map[List[Str]] = {}
  for item in items {
    if !lib.j_is_str(lib.j_get(item, "kind"), "env") { continue }
    let source = lib.j_get(item, "source") ?? lib.JNull
    if lib.j_is_str(lib.j_get(source, "type"), "rc") {
      let file = lib.j_str(lib.j_get(source, "file")) ?? ""
      let name = lib.j_str(lib.j_get(item, "name")) ?? ""
      let existing = rc_names.get(file) ?? []
      rc_names[file] = existing + [name]
    }
  }
  var rc_values: Map[Map[Str]] = {}
  var tokens: List[Token] = []
  var files: List[PreparedFile] = []
  let selection_home = lib.j_str(lib.j_get(selection, "home"))
  for item in items {
    if lib.j_is_str(lib.j_get(item, "kind"), "env") {
      let source = lib.j_get(item, "source") ?? lib.JNull
      if lib.j_is_str(lib.j_get(source, "type"), "rc") {
        let file = lib.j_str(lib.j_get(source, "file")) ?? ""
        if !(file in rc_values) {
          rc_values[file] = read_rc(file, rc_names.get(file) ?? [])
        }
      }
      let got = read_value(source, rc_values)
      let name = lib.j_str(lib.j_get(item, "name")) ?? ""
      let value = got.value
      if got.error != null or value == null or (value ?? "").byte_len() > lib.SECRET_MAX_VALUE
        or invalid_value(value ?? "") {
        return fail_outcome(f"{name}: could not prepare a valid header value; nothing written", 1)
      }
      tokens += [Token(name: name, hosts: lib.token_hosts(name), value: value ?? "")]
    } else {
      for file in lib.j_array(lib.j_get(item, "files")) {
        let reference = file_ref_from_j(file)
        let transformed = content.file_content(reference, home: selection_home)
        if transformed.error != null or transformed.text.byte_len() > lib.FILE_MAX_VALUE {
          return fail_outcome(f"~/{reference.path}: config could not be prepared; nothing written", 1)
        }
        files += [PreparedFile(path: reference.path, text: transformed.text)]
      }
    }
  }
  var replaced_names: List[Str] = []
  for token in tokens { replaced_names += [token.name] }
  let staying = [secret for secret in prepared.secrets if !((lib.j_str(lib.j_get(secret, "name")) ?? "") in replaced_names)]
  var token_bytes = 0
  for token in tokens { token_bytes += token.value.byte_len() }
  var staying_bytes = 0
  for secret in staying { staying_bytes += secret_size(secret) }
  let totals = Totals(items: staying.len() + tokens.len(), maxItems: max_items, bytes: staying_bytes + token_bytes,
                      maxBytes: max_bytes)
  if totals.items > max_items or totals.bytes > max_bytes {
    let message = f"over the org Secret limits, nothing written: {totals.items} items of {max_items}, {lib.human(totals.bytes)} of {lib.human(max_bytes)}"
    return fail_outcome(message, 3, true, totals)
  }
  var file_bytes = 0
  for file in files { file_bytes += file.text.byte_len() }
  var file_entries: List[lib.J] = []
  for file in files {
    file_entries += [lib.jobj([lib.field("path", lib.jstr(file.path)), lib.field("text", lib.jstr(file.text))])]
  }
  let file_input = lib.render_compact(lib.jobj([lib.field("files", lib.jarr(file_entries))]))
  if file_bytes > lib.FILE_MAX_TOTAL or file_input.byte_len() > 1024 * 1024 {
    return fail_outcome("config copies exceed the transfer limit; nothing written", 3, true, totals)
  }
  var manifest = lib.read_manifest(manifest_path)
  var ok = true
  for token in tokens {
    let byte_count = token.value.byte_len()
    var status = if dry_run { "would save" } else { "failed" }
    if !dry_run {
      var args = [instabox, "secrets", "set", token.name, "--org", org_id]
      for host in token.hosts { args += ["--host", host] }
      args += ["--json"]
      let response = lib.run_command(args, input: bytes.from_text(token.value + "\n"))
      var accepted = false
      if response.ok {
        match lib.parse_ordered(response.stdout) {
          Ok(saved) => {
            if lib.j_is_str(lib.j_get(saved, "name"), token.name)
              and lib.j_is_str(lib.j_get(saved, "orgId"), org_id)
              and lib.j_truthy(lib.j_get(saved, "id"))
              and lib.j_safe_int(lib.j_get(saved, "version"))
              and token_hosts_match(saved, token.hosts) {
              status = "saved"
              manifest = replace_manifest_secret(manifest, org_id, token.name, saved)
              accepted = true
            }
          }
          Err(_) => {}
        }
      }
      if !accepted { ok = false }
    }
    let host_list = token.hosts.join(separator: ",")
    print (f"{status} {token.name} (for {host_list}, {byte_count} bytes) in {org_id}")
  }
  if !dry_run and tokens.len() > 0 {
    match save_manifest(manifest_path, manifest) {
      Ok(_) => {}
      Err(failure) => { return fail_outcome(failure.message, 1, true, totals) }
    }
  }
  if !ok {
    return fail_outcome("some Secrets could not be saved; sandbox selections and config files were not changed; saved Secrets remain in the org",
                        1, true, totals)
  }
  for target in prepared.targets {
    if dry_run {
      print (f"would update explicit Secret selections and copy {files.len()} config files to {target.id}; existing selections are preserved")
      continue
    }
    let outcome = configure_target(instabox, target, tokens, files, file_input, install, manifest)
    manifest = outcome.manifest
    if outcome.error != null {
      ok = false
      let detail = outcome.error ?? ""
      print (f"failed {target.id}: {detail}")
    } else {
      let suffix = if lib.j_is_str(lib.j_get(target.box, "state"), "running") {
        "; existing application processes may need a restart"
      } else {
        "; the Secret selection applies at the next start"
      }
      print (f"configured {target.id}{suffix}")
    }
  }
  if !dry_run and prepared.targets.len() > 0 {
    match save_manifest(manifest_path, manifest) {
      Ok(_) => {}
      Err(failure) => { return fail_outcome(failure.message, 1, true, totals) }
    }
  }
  PushOutcome(ok: ok, code: if ok { 0 } else { 1 }, hasTotals: true, totalsItems: totals.items,
              totalsMaxItems: totals.maxItems, totalsBytes: totals.bytes, totalsMaxBytes: totals.maxBytes)
}

proc main() -> Int {
  var words = args
  var at = -1
  for index in range(words.len()) {
    if words[index] == "--selection" {
      at = index
      break
    }
  }
  if at < 0 or at + 1 >= words.len() or words[at + 1].is_empty() {
    eprint "usage: push.xsh --selection selection.json [--dry-run]"
    return 2
  }
  let file = words[at + 1]
  words = words[0..at] + words[at + 2..words.len()]
  for word in words {
    if word != "--dry-run" {
      eprint "unknown push arguments"
      return 2
    }
  }
  let dry_run = "--dry-run" in words
  let selection_text = match Path(file).read_text() {
    Ok(found) => found
    Err(failure) => {
      eprint f"{failure.message}"
      return 1
    }
  }
  let selection = match lib.parse_ordered(selection_text) {
    Ok(value) => value
    Err(failure) => {
      eprint f"{failure.message}"
      return 1
    }
  }
  let module_file = module.path()
  if module_file == null {
    eprint "push.xsh has no source path"
    return 1
  }
  let source_path = module_file ?? Path(".")
  let install_path = lib.join_path(source_path.parent().display(), "install-files.py")
  let install_source = match install_path.read_text() {
    Ok(found) => found
    Err(failure) => {
      eprint f"{failure.message}"
      return 1
    }
  }
  let instabox_name = env.get("INSTABOX_BIN") ?? ""
  let instabox = if instabox_name.is_empty() { "instabox" } else { instabox_name }
  let outcome = run_push(selection, instabox, dry_run, lib.manifest_path(), install_source)
  if outcome.hasTotals {
    let line = f"Org Secrets after this: {outcome.totalsItems} of {outcome.totalsMaxItems}, {lib.human(outcome.totalsBytes)} of {lib.human(outcome.totalsMaxBytes)}. Config files use no Secret quota."
    print $line
  }
  let leftover = lib.j_get(selection, "leftover")
  if leftover != null and lib.j_is_array(leftover) {
    let entries = lib.j_array(leftover)
    if entries.len() > 0 {
      let names = [lib.j_str(entry) ?? "" for entry in entries].join(separator: " ")
      let line = f"Previously saved and left unchanged: {names}. Remove only if intended: instabox secrets rm --yes NAME --org ORG."
      print $line
    }
  }
  outcome.code
}

if lib.is_main(module.path()) { exit main() }
