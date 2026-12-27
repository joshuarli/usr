##! Shared settings and helpers for the instabox basic setup scripts.
##!
##! Credential values are never returned to an agent, stored in a file or printed.

## A credential-holding environment variable name, with an optional rotation or environment suffix.
export const SECRET_NAME_RX = rx"""(?i)(?:^|_)(?:API_?KEY|APIKEY|KEY_?SECRET|TOKEN|ACCESS_?TOKEN|AUTH_?TOKEN|REFRESH_?TOKEN|SECRET|SECRET_?KEY|CLIENT_?SECRET|ACCESS_?KEY|ACCESS_?KEY_?ID|PASSWORD|PASSWD|PASS|PAT|PRIVATE_?KEY|CREDENTIALS?)(?:_(?:\d+|V\d+|OLD|NEW|PREV|PREVIOUS|BAK|BACKUP|ALT|PROD|PRODUCTION|DEV|STAGING|STAGE|TEST|LOCAL|CI))?$"""

## Token shapes that are credentials whatever they are called.
export const SECRET_VALUE_RX = rx"""\bgh[pousr]_[A-Za-z0-9]{20,}|\bgithub_pat_[A-Za-z0-9_]{20,}|\bsk-[A-Za-z0-9_-]{20,}|\bAKIA[0-9A-Z]{16}\b|\bASIA[0-9A-Z]{16}\b|\bxox[abposr]-[A-Za-z0-9-]{10,}|\bglpat-[A-Za-z0-9_-]{20,}|\bnpm_[A-Za-z0-9]{30,}|\bAIza[0-9A-Za-z_-]{35}|-----BEGIN [A-Z ]*PRIVATE KEY-----|[a-z][a-z0-9+.-]*://[^/\s:@'"]+:[^@\s'"/]+@"""

## A config key/value line whose key names a credential. \s is ASCII only here, so the Unicode spaces are listed.
export const SECRET_KEY_LINE_RX = rx"""(?i)(?:^|[\s\x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}{,;:])["']?[\w.-]*(?:token|password|passwd|secret|api[_-]?key|apikey|_auth|authorization|extraheader|private[_-]?key)[\w.-]*["']?[\s\x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}]*[=:][\s\x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}]*["']?(?![0-9.]+\b|true\b|false\b)[^\s\x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}"',}]"""

## Lines in macOS configs that mean nothing on the Linux box.
export const MACOS_ONLY_RX = rx"""(?i)/opt/homebrew|/usr/local/Cellar|/usr/local/Homebrew|/Applications/|/Library/|\bosxkeychain\b|\bUseKeychain\b|\bpbcopy\b|\bpbpaste\b|\bosascript\b|\breattach-to-user-namespace\b|\bterminal-notifier\b|\bafplay\b|/System/|\.orbstack/|1password.*agent\.sock|\bsecurity (?:find|add)-[a-z-]*password\b"""

const SECRET_NAME_OK_RX = rx"""^[A-Za-z_][A-Za-z0-9_]*$"""
const VALID_ID_RX = rx"""^[A-Za-z0-9][A-Za-z0-9_-]{0,127}$"""

const RESERVED_NAMES = ["HOME", "PATH", "USER", "LOGNAME", "SHELL", "TERM", "XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS",
                        "SSL_CERT_FILE", "SSL_CERT_DIR", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "NODE_EXTRA_CA_CERTS"]

const TOKEN_HOSTS: Map[List[Str]] = {
  GH_TOKEN: ["api.github.com", "github.com"],
  GITHUB_TOKEN: ["api.github.com", "github.com"],
  ANTHROPIC_API_KEY: ["api.anthropic.com"],
  OPENAI_API_KEY: ["api.openai.com"],
  GEMINI_API_KEY: ["generativelanguage.googleapis.com"],
  GOOGLE_API_KEY: ["generativelanguage.googleapis.com"],
  GOOGLE_GENERATIVE_AI_API_KEY: ["generativelanguage.googleapis.com"],
  OPENROUTER_API_KEY: ["openrouter.ai"],
  GROQ_API_KEY: ["api.groq.com"],
  MISTRAL_API_KEY: ["api.mistral.ai"],
  DEEPSEEK_API_KEY: ["api.deepseek.com"],
  XAI_API_KEY: ["api.x.ai"],
  TOGETHER_API_KEY: ["api.together.ai", "api.together.xyz"],
  FIREWORKS_API_KEY: ["api.fireworks.ai"],
  PERPLEXITY_API_KEY: ["api.perplexity.ai"],
  COHERE_API_KEY: ["api.cohere.ai", "api.cohere.com"],
  VOYAGE_API_KEY: ["api.voyageai.com"],
  REPLICATE_API_TOKEN: ["api.replicate.com"],
  ELEVENLABS_API_KEY: ["api.elevenlabs.io"],
  TAVILY_API_KEY: ["api.tavily.com"],
  EXA_API_KEY: ["api.exa.ai"],
  FIRECRAWL_API_KEY: ["api.firecrawl.dev"],
  BRAVE_API_KEY: ["api.search.brave.com"],
  HF_TOKEN: ["huggingface.co", "router.huggingface.co"],
  HUGGING_FACE_HUB_TOKEN: ["huggingface.co", "router.huggingface.co"],
  NPM_TOKEN: ["registry.npmjs.org"],
  VERCEL_TOKEN: ["api.vercel.com"],
  NETLIFY_AUTH_TOKEN: ["api.netlify.com"],
  CLOUDFLARE_API_TOKEN: ["api.cloudflare.com"],
  SUPABASE_ACCESS_TOKEN: ["api.supabase.com"],
  RENDER_API_KEY: ["api.render.com"],
  NEON_API_KEY: ["console.neon.tech"],
  SENTRY_AUTH_TOKEN: ["sentry.io"],
  LINEAR_API_KEY: ["api.linear.app"],
  GITLAB_TOKEN: ["gitlab.com"],
  DIGITALOCEAN_ACCESS_TOKEN: ["api.digitalocean.com"],
}

## Scan and approved-selection format: proxy-only Secrets with registry hosts.
export const FORMAT = 5

## Largest Secret value size in bytes.
export const SECRET_MAX_VALUE = 64 * 1024
## Largest total size of org Secrets in bytes.
export const SECRET_MAX_TOTAL = 256 * 1024
## Largest number of org Secrets.
export const SECRET_MAX_ITEMS = 100
## Largest copied config file size in bytes.
export const FILE_MAX_VALUE = 64 * 1024
## Largest total copied config size in bytes.
export const FILE_MAX_TOTAL = 512 * 1024
## The guest home path.
export const BOX_HOME = "/data/home"

## Shell startup files: read for exported tokens only. They do not move.
export const SHELL_RC: List[Str] = [".zshenv", ".zprofile", ".zshrc", ".bash_profile", ".bash_login", ".profile", ".bashrc",
                                     ".bash_aliases"]

## One ordered JSON member.
export type JMember = {key: Str, value: J}

## A JSON value whose object members keep their insertion order.
export enum J { JNull, JBool(Bool), JInt(Int), JFloat(Float), JStr(Str), JArr(List[J]), JObj(List[JMember]) }

## A file selected for copying into a sandbox.
export type FileRef = {path: Str, src: Str, transform: Str, bytes: Int}

## Where a credential comes from.
export enum Source { SrcEnv(Str), SrcRc(Str, Str), SrcCmd(List[Str]) }

## A process run result with Node's status convention.
export type RunResult = {ok: Bool, status: Int?, stdout: Str, stderr: Str}

## One filesystem metadata summary.
export type FileStat = {kind: Str, size: Int}

## Errors from the plan steps; Quota maps to exit 3.
export error PlanError = Invalid(message: Str) | Quota(message: Str)

pure quote(text: Str) -> Str {
  json.encode(text) ?? "\"\""
}

## Builds a JSON string value.
export pure jstr(value: Str) -> J {
  JStr(value)
}

## Builds a JSON integer value.
export pure jint(value: Int) -> J {
  JInt(value)
}

## Builds a JSON boolean value.
export pure jbool(value: Bool) -> J {
  JBool(value)
}

## Builds a JSON null value.
export pure jnull() -> J {
  JNull
}

## Builds a JSON array value.
export pure jarr(values: List[J]) -> J {
  JArr(values)
}

## Builds a JSON object value from ordered members.
export pure jobj(members: List[JMember]) -> J {
  JObj(members)
}

## Builds one ordered object member.
export pure field(key: Str, value: J) -> JMember {
  {key: key, value: value}
}

pure render_float(value: Float) -> Str {
  json.encode(value) ?? "null"
}

## Renders a value as compact JSON text.
export pure render_compact(value: J) -> Str {
  match value {
    JNull => { "null" }
    JBool(flag) => { if flag { "true" } else { "false" } }
    JInt(number) => { f"{number}" }
    JFloat(number) => { render_float(number) }
    JStr(text) => { quote(text) }
    JArr(items) => { "[" + [render_compact(item) for item in items].join(",") + "]" }
    JObj(members) => { "{" + [quote(member.key) + ":" + render_compact(member.value) for member in members].join(",") + "}" }
  }
}

## Renders a value as two-space-indented JSON text without a trailing newline.
export pure render_pretty(value: J, indent: Str = "") -> Str {
  match value {
    JNull => { "null" }
    JBool(flag) => { if flag { "true" } else { "false" } }
    JInt(number) => { f"{number}" }
    JFloat(number) => { render_float(number) }
    JStr(text) => { quote(text) }
    JArr(items) => {
      if items.len() == 0 { return "[]" }
      let rows = [indent + "  " + render_pretty(item, indent + "  ") for item in items]
      "[\n" + rows.join(",\n") + "\n" + indent + "]"
    }
    JObj(members) => {
      if members.len() == 0 { return "{}" }
      let rows = [indent + "  " + quote(member.key) + ": " + render_pretty(member.value, indent + "  ") for member in members]
      "{\n" + rows.join(",\n") + "\n" + indent + "}"
    }
  }
}

## Reads a JSON document into an ordered value tree.
export proc parse_ordered(text: Str) -> Result[J, Error] {
  let decoded = json.decode(text)?
  build_ordered(text, decoded, [])
}

proc build_ordered(text: Str, value: Any, path: List[Union[Str, Int]]) -> Result[J, Error] {
  if value == null { return Ok(JNull) }
  if value is Bool { return Ok(JBool(value.require(Bool)?)) }
  if value is Int { return Ok(JInt(value.require(Int)?)) }
  if value is Float {
    let number = value.require(Float)?
    match number.floor() {
      Ok(whole) => {
        if number == whole.float() and whole <= 9007199254740991 and whole >= -9007199254740991 { return Ok(JInt(whole)) }
      }
      Err(_) => {}
    }
    return Ok(JFloat(number))
  }
  if value is Str { return Ok(JStr(value.require(Str)?)) }
  if value is List[Any] {
    let items = value.require(List[Any])?
    var out: List[J] = []
    for index in range(items.len()) {
      out += [build_ordered(text, items[index], path + [index])?]
    }
    return Ok(JArr(out))
  }
  if value is Map[Any] {
    let table = value.require(Map[Any])?
    var out: List[JMember] = []
    for key in json.declared_keys(text, path)? {
      out += [field(key, build_ordered(text, table.get(key)?, path + [key])?)]
    }
    return Ok(JObj(out))
  }
  fail "unsupported JSON value"
}

## Reads a member of an ordered object, or null when it is absent.
export pure j_get(value: J, key: Str) -> J? {
  match value {
    JObj(members) => {
      for member in members {
        if member.key == key { return member.value }
      }
      null
    }
    else => null
  }
}

## Replaces or appends an ordered object member.
export pure j_set(value: J, key: Str, item: J) -> J {
  match value {
    JObj(members) => {
      var out: List[JMember] = []
      var found = false
      for member in members {
        if member.key == key {
          out += [field(key, item)]
          found = true
        } else {
          out += [member]
        }
      }
      if !found { out += [field(key, item)] }
      JObj(out)
    }
    else => value
  }
}

## Removes one member from an ordered object.
export pure j_remove(value: J, key: Str) -> J {
  match value {
    JObj(members) => JObj([member for member in members if member.key != key])
    else => value
  }
}

## Appends a value to an ordered array.
export pure j_push(value: J, item: J) -> J {
  match value {
    JArr(items) => JArr(items + [item])
    else => value
  }
}

## The array items of an ordered value, or an empty list.
export pure j_array(value: J?) -> List[J] {
  if value == null { return [] }
  match value {
    JArr(items) => items
    else => []
  }
}

## Whether an ordered value is an array.
export pure j_is_array(value: J?) -> Bool {
  if value == null { return false }
  match value {
    JArr(_) => true
    else => false
  }
}

## The string of an ordered value, or null.
export pure j_str(value: J?) -> Str? {
  if value == null { return null }
  match value {
    JStr(text) => text
    else => null
  }
}

## An integer from an ordered number value, or null.
export pure j_int(value: J?) -> Int? {
  if value == null { return null }
  match value {
    JInt(number) => number
    JFloat(number) => {
      if number >= -9007199254740991.0 and number <= 9007199254740991.0 {
        match number.floor() {
          Ok(whole) => {
            if number == whole.float() { return whole }
          }
          Err(_) => {}
        }
      }
      null
    }
    else => null
  }
}

## JavaScript truthiness of an ordered value; absent is false.
export pure j_truthy(value: J?) -> Bool {
  if value == null { return false }
  match value {
    JNull => { false }
    JBool(flag) => { flag }
    JInt(number) => { number != 0 }
    JFloat(number) => { number != 0.0 }
    JStr(text) => { !text.is_empty() }
    JArr(_) => { true }
    JObj(_) => { true }
  }
}

## Whether a value is a safe integer.
export pure j_safe_int(value: J?) -> Bool {
  if value == null { return false }
  match value {
    JInt(number) => { number >= -9007199254740991 and number <= 9007199254740991 }
    JFloat(number) => {
      if number < -9007199254740991.0 or number > 9007199254740991.0 { return false }
      match number.floor() {
        Ok(whole) => number == whole.float()
        Err(_) => false
      }
    }
    else => false
  }
}

## Whether the ordered value equals a string exactly.
export pure j_is_str(value: J?, text: Str) -> Bool {
  if value == null { return false }
  match value {
    JStr(got) => got == text
    else => false
  }
}

## Whether a variable name holds a credential.
export pure is_secret_name(name: Str) -> Bool {
  SECRET_NAME_RX.matches(name)
}

## Whether a variable name is allowed as a Secret name.
export pure secret_name_ok(name: Str) -> Bool {
  SECRET_NAME_OK_RX.matches(name) and name.byte_len() <= 128 and name not in RESERVED_NAMES
    and !name.starts_with("INSTABOX_") and !name.starts_with("SSH_")
}

## Whether text contains a credential-shaped value.
export pure secret_value(text: Str) -> Bool {
  SECRET_VALUE_RX.matches(text)
}

## Whether a config line looks like it assigns a credential.
export pure secret_key_line(text: Str) -> Bool {
  SECRET_KEY_LINE_RX.matches(text)
}

## Whether a line is macOS-only configuration.
export pure macos_only(text: Str) -> Bool {
  MACOS_ONLY_RX.matches(text)
}

## Whether a name is in the token host registry.
export pure has_token_host(name: Str) -> Bool {
  name in TOKEN_HOSTS
}

## The hosts of a registry token; empty when the name is unknown.
export pure token_hosts(name: Str) -> List[Str] {
  TOKEN_HOSTS.get(name) ?? []
}

## Every registry token name in code-point order.
export pure token_host_names() -> List[Str] {
  TOKEN_HOSTS.keys() |> sort()
}

## Deduplicates and sorts strings in code-point order.
export pure unique_sorted(values: List[Str]) -> List[Str] {
  var seen: List[Str] = []
  for value in values {
    if value not in seen { seen += [value] }
  }
  seen |> sort()
}

pure utf16_len(text: Str) -> Int {
  var total = 0
  for ch in text {
    total += if ch.byte_len() == 4 { 2 } else { 1 }
  }
  total
}

## Whether a copy target is a safe home-relative path.
export pure config_path_ok(path: Str) -> Bool {
  if path.is_empty() or path.starts_with("/") { return false }
  if utf16_len(path) > 255 { return false }
  for ch in path {
    let code = ch.byte_at(0) ?? 0
    if code < 32 or code == 127 or ch == "\\" { return false }
  }
  let parts = path.split("/")
  for part in parts {
    if part.is_empty() or part == "." or part.starts_with("..") { return false }
  }
  true
}

## Whether an identifier is a valid stable org or sandbox ID.
export pure valid_id(value: Str) -> Bool {
  VALID_ID_RX.matches(value)
}

## Joins two path spellings with Node's `path.join` semantics and lexically normalizes the result.
export pure join_path(base: Str, child: Str) -> Path {
  if base.is_empty() { return Path(child).normalize() }
  if child.is_empty() { return Path(base).normalize() }
  Path(base + "/" + child).normalize()
}

## Resolves a path spelling against the current directory.
export proc absolute_path(spelling: Str) -> Result[Path, Error] {
  if spelling.starts_with("/") { return Ok(Path(spelling).normalize()) }
  let cwd = fs.cwd()?
  Ok(join_path(cwd.display(), spelling))
}

## The home-relative path of an absolute target when it stays inside home.
export pure home_relative(home: Path, target: Path) -> Str? {
  let base = home.normalize()
  let full = target.normalize()
  if full == base { return null }
  if !full.starts_with(base) { return null }
  match full.strip_prefix(base) {
    Ok(relative) => {
      let text = relative.display()
      if text == "." or !config_path_ok(text) { return null }
      text
    }
    Err(_) => null
  }
}

## Formats a byte count using the skill's compact units.
export pure human(bytes: Int) -> Str {
  if bytes < 1024 { return f"{bytes} B" }
  let units = ["KB", "MB", "GB"]
  var value = bytes.float() / 1024.0
  var index = 0
  while value >= 1024.0 and index < units.len() - 1 {
    value = value / 1024.0
    index += 1
  }
  if value >= 10.0 {
    let rounded = (value + 0.5).floor() ?? 0
    f"{rounded} {units[index]}"
  } else {
    let scaled = (value * 10.0 + 0.5).floor() ?? 0
    f"{scaled / 10}.{scaled % 10} {units[index]}"
  }
}

## The current home directory spelling.
export proc home_dir() -> Str {
  env.get("HOME") ?? ""
}

## The pushed-work manifest path for this home.
export proc manifest_path() -> Path {
  join_path(home_dir(), ".config/instabox-basic-setup/pushed.json")
}

## Reads the pushed-work manifest, falling back to an empty version 3 manifest.
export proc read_manifest(path: Path) -> J {
  let empty = JObj([field("version", JInt(3)), field("secrets", JArr([])), field("files", JArr([]))])
  let text = read_text_or_null(path)
  if text == null { return empty }
  match parse_ordered(text) {
    Err(_) => empty
    Ok(value) => {
      let version_ok = j_int(j_get(value, "version")) == 3
      if version_ok and j_is_array(j_get(value, "secrets")) and j_is_array(j_get(value, "files")) { return value }
      empty
    }
  }
}

## The manifest Secret entries.
export pure manifest_secrets(manifest: J) -> List[J] {
  j_array(j_get(manifest, "secrets"))
}

## The manifest copied-file entries.
export pure manifest_files(manifest: J) -> List[J] {
  j_array(j_get(manifest, "files"))
}

## A Secret identity object for ownership comparison.
export pure secret_identity(secret: J) -> J {
  var members: List[JMember] = []
  for key in ["id", "name", "orgId", "version"] {
    match j_get(secret, key) {
      value => {
        if value != null { members += [field(key, value)] }
      }
    }
  }
  let raw_hosts = j_get(secret, "hosts")
  var hosts: List[Str] = []
  if raw_hosts != null and j_truthy(raw_hosts) {
    match raw_hosts {
      JArr(items) => {
        for item in items {
          if let text = j_str(item) { hosts += [text] }
        }
      }
      JStr(text) => {
        for ch in text { hosts += [ch] }
      }
      else => {}
    }
  }
  members += [field("hosts", JArr([JStr(host) for host in unique_sorted(hosts)]))]
  JObj(members)
}

## Whether two Secret metadata objects have the same identity.
export pure same_secret(left: J?, right: J?) -> Bool {
  if left == null or right == null { return false }
  if !j_truthy(left) or !j_truthy(right) { return false }
  let a = secret_identity(left)
  let b = secret_identity(right)
  render_compact(a) == render_compact(b)
}

pure char_code(ch: Str) -> Int {
  ch.byte_at(0) ?? 0
}

# Node's default locale collation for the ASCII names of Secrets: punctuation, digits, then
# letters case-insensitively, with lowercase before uppercase as the tertiary difference.
pure primary_weight(ch: Str) -> Int {
  let code = char_code(ch)
  if ch == "_" { return 1 }
  if ch == "-" { return 2 }
  if ch == "." { return 3 }
  if code >= 48 and code <= 57 { return 10 + code - 48 }
  if code >= 97 and code <= 122 { return 20 + code - 97 }
  if code >= 65 and code <= 90 { return 20 + code - 65 }
  100 + code
}

pure tertiary_weight(ch: Str) -> Int {
  let code = char_code(ch)
  if code >= 65 and code <= 90 { return 1 }
  0
}

pure locale_compare(left: Str, right: Str) -> Int {
  let a_count = left.count_chars()
  let b_count = right.count_chars()
  let common = if a_count < b_count { a_count } else { b_count }
  for index in range(common) {
    let a = primary_weight(left[index..index + 1])
    let b = primary_weight(right[index..index + 1])
    if a < b { return -1 }
    if a > b { return 1 }
  }
  if a_count < b_count { return -1 }
  if a_count > b_count { return 1 }
  for index in range(common) {
    let a = tertiary_weight(left[index..index + 1])
    let b = tertiary_weight(right[index..index + 1])
    if a < b { return -1 }
    if a > b { return 1 }
  }
  0
}

pure identity_name(identity: J) -> Str {
  j_str(j_get(identity, "name")) ?? ""
}

## Sorts Secret identities by name with Node's default collation.
export pure sort_identities(identities: List[J]) -> List[J] {
  var out: List[J] = []
  for identity in identities {
    let name = identity_name(identity)
    var index = out.len()
    while index > 0 and locale_compare(name, identity_name(out[index - 1])) < 0 {
      index -= 1
    }
    out = out[0..index] + [identity] + out[index..out.len()]
  }
  out
}

## Controls whether a file stat follows symlinks.
export proc stat_or_null(path: Path) -> FileStat? {
  match fs.stat(path, follow_symlinks: true) {
    Ok(info) => FileStat(kind: info.kind, size: info.size)
    Err(_) => null
  }
}

## Reads a file as text with replacement decoding, or null when unreadable.
export proc read_text_or_null(path: Path) -> Str? {
  match path.read_bytes() {
    Ok(data) => data.decode_lossy()
    Err(_) => null
  }
}

## Lists every regular file below a directory as home-relative paths, sorted.
export proc list_files(root: Path, skip: List[Str], rel: Str = "", depth: Int = 0) -> List[Str] {
  if depth > 8 { return [] }
  let folder = if rel.is_empty() { root } else { join_path(root.display(), rel) }
  let entries = match fs.children(folder, ordered: true) {
    Ok(children) => children |> map .name |> sort()
    Err(_) => { return [] }
  }
  var out: List[Str] = []
  for name in entries {
    if name in skip { continue }
    let relative = if rel.is_empty() { name } else { f"{rel}/{name}" }
    let info = stat_or_null(join_path(root.display(), relative))
    if info == null { continue }
    if info?.kind == "dir" {
      out += list_files(root, skip, relative, depth + 1)
    } else if info?.kind == "file" {
      out += [relative]
    }
  }
  out
}

## Runs a command without a shell and captures its streams in memory.
export proc run_command(argv: List[Str], home: Str? = null, input: Bytes? = null, timeout: Duration = 30s) -> RunResult {
  let captured = if input != null {
    let data = input
    if home != null {
      let folder = home
      env ({HOME: folder}) { run.capture --bytes --timeout=timeout @argv < data }
    } else {
      try run.capture --bytes --timeout=timeout @argv < data
    }
  } else {
    let empty_input = p"/dev/null"
    if home != null {
      let folder = home
      env ({HOME: folder}) { run.capture --bytes --timeout=timeout @argv < empty_input }
    } else {
      try run.capture --bytes --timeout=timeout @argv < empty_input
    }
  }
  match captured {
    Ok(out) => {
      let status = out.status
      if status.exited() {
        let code = status.exit_code() ?? 0
        return RunResult(ok: code == 0, status: code, stdout: out.stdout.decode_lossy(), stderr: out.stderr.decode_lossy())
      }
      RunResult(ok: false, status: null, stdout: out.stdout.decode_lossy(), stderr: out.stderr.decode_lossy())
    }
    Err(_) => RunResult(ok: false, status: null, stdout: "", stderr: "")
  }
}

## Whether a command name exists as a file or symlink on PATH.
export proc has_command(name: Str) -> Bool {
  let path = env.get("PATH") ?? ""
  for folder in path.split(":") {
    if folder.is_empty() { continue }
    let candidate = join_path(folder, name)
    match fs.stat(candidate, follow_symlinks: false) {
      Ok(info) => {
        if info.kind == "file" or info.kind == "symlink" { return true }
      }
      Err(_) => {}
    }
  }
  false
}

## Resolves a file read error to Node's error-code spelling.
export pure errno_code(errno: Int?) -> Str {
  match errno {
    2 => "ENOENT"
    13 => "EACCES"
    1 => "EPERM"
    21 => "EISDIR"
    20 => "ENOTDIR"
    17 => "EEXIST"
    22 => "EINVAL"
    40 => "ELOOP"
    62 => "ELOOP"
    36 => "ENAMETOOLONG"
    63 => "ENAMETOOLONG"
    else => "unreadable"
  }
}

## Whether this module is the script entry point.
export proc is_main(self_path: Path?) -> Bool {
  if self_path == null { return false }
  let target = self_path
  match process.script_path() {
    Ok(entry) => {
      let resolved = entry.resolve() ?? entry
      resolved == target
    }
    Err(_) => false
  }
}
