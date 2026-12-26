##! Git hooks for joshuarli and laputa-systems clones, run as hook.xsh EVENT [GIT-HOOK-ARGS]. Exit 4 refuses the commit, and any other failure means that the check did not finish; docs/development.md describes the checks.

type Settings = {exclude: List[Str]}
type Staged = {raw: Bytes, name: Str, added: Bool}
type YamlEntry = {key: Int, value: Int}
type YamlNode = {anchor: Str?, column: Int, end_column: Int, end_line: Int, entries: List[YamlEntry], items: List[Int], kind: Str, line: Int, style: Str, tag: Str?, target: Int?, text: Str}

const REFUSED = 4
const SETTINGS = p"owned-hooks.toml"
const MAX_ADDED_KIB = 2048
# Up to about this many paths, searching the listing for each is faster than collecting every tracked directory.
const SEARCHED_PATHS = 400
# policy:begin commit-rule
# Generated from tools/policy/contract_rules.xsh; run make generate.
const COMMIT_TYPES = "feat|fix|perf|refactor|docs|test|build|ci|chore|revert"
const SUBJECT_MAX = 72
# policy:end commit-rule
const YAML_CORE = "tag:yaml.org,2002:"

# Directories that hold malformed files and throwaway keys on purpose.
const EXCLUDED = rx"(^|/)([^/]*[-_.]?tests?([-_.][^/]*)?|(test|cert)data|[^/]*fixtures|corpus|examples|oracle|bogo|vendor|third[-_]party)/"
const JSON_NAME = rx"[^/]\.(?i:ejson|geojson|ipynb|json|jsonld|piskel|xctestplan)$|(^|/)(\.(babelrc|bowerrc|csslintrc|jshintrc|mention-bot)|Pipfile\.lock)$"
# These files are JSON with comments.
const JSONC_NAME = rx"(^|/)([jt]sconfig[^/]*|\.oxlintrc)\.json$|(^|/)\.(vscode|devcontainer)/"
const TOML_NAME = rx"[^/]\.(?i:toml)$|(^|/)((Cargo|poetry|uv)\.lock|([^/]*\.)?Pipfile(\.[^/]*)?)$"
const YAML_NAME = rx"[^/]\.(?i:eyaml|yaml|yamlld|yml)$|(^|/)\.(ansible-lint|clang-format|clang-tidy|salt-lint|yamllint)$"
const BINARY_NAME = rx"[^/]\.(?i:ai|asar|avif|bmp|bz2|bz3|dll|ear|eot|eps|exe|fits|ggb|gif|gz|icns|ico|jar|jpeg|jpg|mscz|otf|p12|pdf|png|pyz|pyzw|so|swf|tar|tgz|tif|tiff|ttf|war|wav|webp|whl|woff|woff2|zip)$"
# TLS and SSH sources and their docs spell out key headers.
const KEY_SOURCE_NAME = rx"\.(md|patch|py|rs|xsh|zig)$"
const KEY = rx"BEGIN ((RSA|DSA|EC|OPENSSH|SSH2 ENCRYPTED|ENCRYPTED) )?PRIVATE KEY|BEGIN PGP PRIVATE KEY BLOCK|PuTTY-User-Key-File-2|BEGIN OpenVPN Static key V1"
const CONFLICT = rx"(?m)^(<<<<<<<|>>>>>>>) "
const YAML_FORBIDDEN = rx"[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x{84}\x{86}-\x{9F}\x{FEFF}\x{FFFE}\x{FFFF}]"

proc forge_host() -> Str {
  let forge = rx"\s".replace(env.get_or("GH_HOST", "") ?? "", with: "").lower()
  if ".." not in forge and rx"^[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?$".matches(forge) { forge } else { "github.com" }
}

pure owner_of(url: Str, forge: Str) -> Str {
  let form = if "://" in url { rx"^[^/]*://(?:[^/]*@)?([^/]*)/(joshuarli|laputa-systems)/" } else { rx"^[^@]*@([^:]*):(joshuarli|laputa-systems)/" }
  let found = form.captures(url)
  if found.len() > 0 and found[1].lower() in ["github.com", "github.com:443", forge] { found[2] } else { "" }
}

proc remote_urls() -> Result[Bytes, Error] {
  run.bytes --accept=[0, 1] git config -z --get-regexp "^remote\\..*\\.url$"
}

proc staged_names() -> Result[Bytes, Error] {
  run.bytes git diff --cached --name-status --diff-filter=d -z
}

proc hooks_apply(remotes: Bytes) -> Result[Bool, Error] {
  let forge = forge_host()
  let owners = [owner_of(url, forge) for entry in remotes.decode_lossy().split("\0") for url in entry.split("\n")[1..]]
  Ok("laputa-systems" in owners or ("joshuarli" in owners and SETTINGS.exists()?))
}

proc refuse_subject(message: Path) -> Result[Bool, Error] {
  let line = (run.bytes git stripspace --strip-comments < $message ?).split(b"\n")[0]
  let subject = line.decode_lossy()
  return Ok(false) when subject == "" or rx"^(Merge|Revert|fixup!|squash!|amend!) ".matches(subject)
  let length = subject.count_chars()
  let shape = regex.compile(f"^({COMMIT_TYPES})(\\([^()]+\\))?!?: ([^A-Z ]|[A-Z][^a-z]).*[^.]$")?
  return Ok(false) when length <= SUBJECT_MAX and shape.matches(subject) and line.utf8() is Ok(_)
  eprint f"commit-msg: refused subject ({length} characters): {subject}"
  eprint f"commit-msg: write \"type(scope): subject\": type {COMMIT_TYPES}; lowercase imperative; at most {SUBJECT_MAX} characters; no final period"
  Ok(true)
}

pure staged_files(listing: Bytes) -> List[Staged] {
  let fields = listing.split(b"\0")
  var staged: List[Staged] = []
  var at = 0
  while at + 1 < fields.len() {
    let moved = fields[at].starts_with(b"R") or fields[at].starts_with(b"C")
    let raw = fields[if moved { at + 2 } else { at + 1 }]
    staged = staged.push(Staged(raw: raw, name: raw.decode_lossy(), added: fields[at] == b"A"))
    at += if moved { 3 } else { 2 }
  }
  staged
}

pure with_parents(names: List[Str]) -> List[Str] {
  var directories: Set[Str] = set.empty()
  var last = ""
  for name in names {
    # Git lists names in order, so most share the directory of the name before.
    continue when name.starts_with(last) and name.find("/", start: last.byte_len()) == null
    var end = 0
    var slash = name.find("/")
    while slash != null {
      directories = directories.add(name.byte_slice(0, slash))
      end = slash + 1
      slash = name.find("/", start: end)
    }
    last = name.byte_slice(0, end)
  }
  names + directories.to_list()
}

pure occurrences(listing: Bytes, path: Str) -> Int {
  listing.split(bytes.from_text(f"\0{path}/")).len() + listing.split(bytes.from_text(f"\0{path}\0")).len()
}

proc case_conflicts(relevant: List[Str]) -> Result[List[Str], Error] {
  let tracked = (run.bytes git ls-files -z ?).decode_lossy()
  if relevant.len() < SEARCHED_PATHS {
    let ours = with_parents(relevant)
    let listing = "\0" + tracked.replace("\0", with: "\0\0")
    let exact = bytes.from_text(listing)
    let folded = bytes.from_text(listing.lower())
    return Ok([]) when [path for path in ours if occurrences(folded, path.lower()) != occurrences(exact, path)].is_empty()
  }
  let paths = with_parents([name for name in tracked.split("\0") if name != ""])
  let folded = paths.join(separator: "\0").lower().split("\0")
  return Ok([]) when folded.to_set().len() == paths.len()
  var spellings: Map[Int] = {}
  for key in folded { spellings[key] = (spellings.get(key) ?? 0) + 1 }
  let folded_ours = [path.lower() for path in with_parents(relevant)].to_set()
  Ok([f"{path}: conflicts with another path on a case-insensitive filesystem" for path in paths |> sort() if path.lower() in folded_ours and (spellings.get(path.lower()) ?? 0) > 1])
}

pure problem_of(result: Result[Any, Error]) -> Str? {
  match result {
    Ok(_) => null
    Err(CodecError.Syntax {line: line, message: message, ..} | CodecError.DuplicateKey {line: line, message: message, ..}) => if line == null { message } else { f"line {line}: {message}" }
    Err(failure) => failure.message
  }
}

pure without_mark(text: Str) -> Str {
  if text.starts_with("\u{feff}") { text.byte_slice(3) } else { text }
}

pure json_problem(text: Str) -> Str? {
  let body = without_mark(text)
  let decoded = json.decode(body)
  if decoded is Err(CodecError.Overflow {..}) {
    # JSON itself sets no range for numbers.
    let number = rx"(^|[\[,:])(\s*-?)(0|[1-9][0-9]*)(?:\.([0-9]+))?(?:[eE][+-]?([0-9]+))?"
    return problem_of(json.decode(number.replace(body, with: r"${1}${2}0.${3}${4}${5}")))
  }
  problem_of(decoded)
}

pure toml_problem(text: Str) -> Str? {
  let decoded = toml.decode(text)
  if decoded is Err(CodecError.Overflow {..}) {
    return problem_of(toml.decode(rx"([=,\[]\s*)[+-]?(nan|inf)\b".replace(text, with: "$1 0.0")))
  }
  problem_of(decoded)
}

pure yaml_key(nodes: List[YamlNode], at: Int) -> Str {
  let node = nodes[at]
  if let target = node.target { return yaml_key(nodes, target) }
  match node.kind {
    "sequence" => json.encode([yaml_key(nodes, item) for item in node.items]) ?? ""
    "mapping" => json.encode([[yaml_key(nodes, entry.key), yaml_key(nodes, entry.value)] for entry in node.entries]) ?? ""
    "scalar" if node.style == "plain" => {
      let value = yaml.decode(node.text) ?? node.text
      value.require(Str) ?? json.encode(value) ?? node.text
    }
    else => node.text
  }
}

pure yaml_node_problem(nodes: List[YamlNode], node: YamlNode) -> Str? {
  var seen: Set[Str] = set.empty()
  for entry in node.entries {
    let key = nodes[entry.key]
    if key.style == "plain" and key.text == "<<" {
      let merged = nodes[nodes[entry.value].target ?? entry.value]
      let sources = if merged.kind == "sequence" { [nodes[nodes[item].target ?? item] for item in merged.items] } else { [merged] }
      return f"line {key.line}: a merge key needs a mapping or a list of mappings" when [source for source in sources if source.kind != "mapping"].len() > 0
      continue
    }
    let name = yaml_key(nodes, entry.key)
    return f"line {key.line}: duplicate key {name}" when name in seen
    seen = seen.add(name)
  }
  let tag = node.tag ?? ""
  return null unless tag.starts_with(YAML_CORE)
  let kind = tag.byte_slice(YAML_CORE.byte_len())
  if (kind == "map" and node.kind != "mapping") or (kind == "seq" and node.kind != "sequence") { return f"line {node.line}: the value is not a !!{kind}" }
  if node.kind == "scalar" and yaml.decode(f"!!{kind} {json.encode(node.text) ?? ""}") is Err(CodecError.Syntax {..}) { return f"line {node.line}: the value is not a !!{kind}" }
  null
}

proc yaml_values(text: Str) -> Result[Unit, Error] {
  for document in codec.decode_all("yaml", text)? { let _ = document? }
  Ok()
}

proc yaml_problem(text: Str) -> Str? {
  let body = rx"^%YAML[ \t]+1\.[0-9]+".replace(without_mark(text), with: "%YAML 1.2")
  return "a control character or byte order mark inside the text" when YAML_FORBIDDEN.matches(body)
  match yaml_values(body) {
    Ok(_) => return null
    Err(CodecError.Overflow {..}) => ()
    Err(CodecError.UnsupportedValue {..}) => ()
    Err(CodecError.DuplicateKey {..}) => ()
    Err(failure) => return problem_of(Err(failure))
  }
  # Valid YAML that an XSH value cannot hold: custom tags, keys that are not strings, merge overrides and numbers out of range.
  match yaml.source(body) {
    Ok(documents) => {
      for nodes in documents {
        for node in nodes {
          if let problem = yaml_node_problem(nodes, node) { return problem }
        }
      }
      null
    }
    Err(failure) => problem_of(Err(failure))
  }
}

proc stored_by_lfs(path: Path) -> Result[Bool, Error] {
  Ok((run.bytes git check-attr -z filter -- $path ?).ends_with(b"\0lfs\0"))
}

pure holds_key(data: Bytes) -> Bool {
  # Every form of KEY contains one of these, and searching for them is far cheaper than the expression.
  (data.find(b"BEGIN ") != null or data.find(b"PuTTY-User-Key-File-2") != null) and KEY.matches(data.decode_lossy())
}

proc problems_in(file: Staged, merging: Bool) -> Result[List[Str], Error] {
  let name = file.name
  let path = Path.parse_bytes(file.raw)?
  let found = fs.stat(path)
  return Ok([]) when found is Err(is NotFound)
  let info = found?
  return Ok([]) when info.kind != "file"
  var problems: List[Str] = []
  if file.added and info.size > MAX_ADDED_KIB * 1024 and !stored_by_lfs(path)? {
    problems += [f"{name}: {(info.size + 1023) / 1024} KB exceeds {MAX_ADDED_KIB} KB"]
  }
  let is_json = JSON_NAME.matches(name) and !JSONC_NAME.matches(name)
  let is_toml = TOML_NAME.matches(name)
  let is_yaml = YAML_NAME.matches(name)
  let may_hold_key = !KEY_SOURCE_NAME.matches(name)
  return Ok(problems) when BINARY_NAME.matches(name) or !(is_json or is_toml or is_yaml or may_hold_key or merging)
  let data = path.read_bytes()?
  if merging and CONFLICT.matches(data.decode_lossy()) { problems += [f"{name}: merge conflict marker"] }
  if may_hold_key and holds_key(data) { problems += [f"{name}: private key"] }
  if is_json or is_toml or is_yaml {
    let syntax = match data.utf8() {
      Err(_) => "not UTF-8"
      Ok(text) => if is_json { json_problem(text) } else if is_toml { toml_problem(text) } else { yaml_problem(text) }
    }
    if syntax != null { problems += [f"{name}: {syntax}"] }
  }
  Ok(problems)
}

proc is_merging() -> Result[Bool, Error] {
  let git_dir = env.path("GIT_DIR", fallback: p".git")?
  Ok((git_dir / "MERGE_MSG").exists()? and ((git_dir / "MERGE_HEAD").exists()? or (git_dir / "rebase-apply").exists()? or (git_dir / "rebase-merge").exists()?))
}

pure is_listed(name: Str, exclude: List[Str]) -> Bool {
  [path for path in exclude if name == path or (path.ends_with("/") and name.starts_with(path))].len() > 0
}

proc file_problems(files: List[Staged]) -> Result[List[Str], Error] {
  let merging = is_merging()?
  let found = files |> par-map(jobs: 8) { |file| problems_in(file, merging)? } |> collect()
  Ok([line for lines in found for line in lines])
}

proc refuse_files(listing: Bytes) -> Result[Bool, Error] {
  let exclude = if SETTINGS.exists()? { toml.read(SETTINGS)?.require(Settings)?.exclude } else { [] }
  let staged = [file for file in staged_files(listing) if exclude.is_empty() or !is_listed(file.name, exclude)]
  var checked: List[Staged] = []
  var names: List[Str] = []
  for file in staged {
    let excluded = EXCLUDED.matches(file.name)
    if !excluded { checked += [file] }
    if file.added or !excluded { names += [file.name] }
  }
  return Ok(false) when checked.is_empty()
  # Git lists the tracked names while the files are read.
  let found = [true, false] |> par-map(jobs: 2) { |in_files| if in_files { file_problems(checked)? } else { case_conflicts(names)? } } |> collect()
  let problems = found[0] + found[1]
  for line in problems { eprint f"pre-commit: {line}" }
  if problems.len() > 0 { eprint "pre-commit: refused; if the repository needs such a file, list its path under exclude in owned-hooks.toml" }
  Ok(problems.len() > 0)
}

proc main(event: Str, ...rest: List[Str]) -> Result[Unit, Error] {
  let refused = match event {
    "commit-msg" => hooks_apply(remote_urls()?)? and refuse_subject(Path(rest[0]))?
    "pre-commit" => {
      let answers = [true, false] |> par-map(jobs: 2) { |remotes| if remotes { remote_urls()? } else { staged_names()? } } |> collect()
      hooks_apply(answers[0])? and refuse_files(answers[1])?
    }
    else => false
  }
  exit REFUSED when refused
}
