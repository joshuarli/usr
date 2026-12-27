error SkillError = Invalid

enum Invocation { Auto, Explicit }
enum Action { ListSkills, ShowSkill, ListReferences, CheckSkills, GenerateAdapters }
type Skill = {id: Str, description: Str, invocation: Invocation, location: Path, yaml_file: Path, text: Str, front: List[Str], body: Str, yaml: Str?, digest: Str, resolved: Path}
type Output = {location: Path, old: Str?, content: Str?}

proc fail(message: Str) -> Error { SkillError.Invalid(message) }
pure invocation_text(value: Invocation) -> Str {
  match value { Auto => "auto", Explicit => "explicit" }
}
pure relative(repo: Path, location: Path) -> Str {
  let from = repo.normalize().components()
  let to = location.normalize().components()
  var common = 0
  while common < from.len() and common < to.len() and from[common] == to[common] { common += 1 }
  var parts: List[Str] = []
  for _ in range(from.len() - common) { parts = parts.push("..") }
  for item in to[common..] { parts = parts.push(item.display()) }
  parts.join(separator: "/")
}
proc read_optional(location: Path) -> Result[Str?, Error] {
  if location.exists()? { return Ok(location.read_text()?) }
  Ok(null)
}
proc parse(repo: Path, root: Path) -> Result[List[Skill], Error] {
  var candidates: List[Path] = []
  for entry in fs.children(root, ordered: true)? {
    if entry.name.starts_with(".") { continue }
    let location = entry.path
    let info = fs.stat(location, follow_symlinks: false)?
    if info.kind != "dir" and info.kind != "symlink" { continue }
    match fs.stat(location, follow_symlinks: true) {
      Ok(_) => {}
      Err(failure) => {
        if failure.errno == 2 { return Err(fail(f"{relative(repo, location)}: ENOENT: no such file or directory, stat '{location}'")) }
        return Err(fail(f"{relative(repo, location)}: {failure.message}"))
      }
    }
    let target = location.resolve()?
    if !target.is_dir()? { continue }
    let file = fp"{location}/SKILL.md"
    if !file.exists()? {
      let orders = fp"{location}/commissions"
      if orders.exists()? and orders.is_dir()? { continue }
      let result = run.capture --text git -C $root check-ignore -q -- f"{entry.name}/"
      if result.status.ok { continue }
      let code = result.status.exit_code()?
      if code != 1 { return Err(fail(f"{relative(repo, location)}: no SKILL.md, and git check-ignore failed (exit {code})")) }
      let ignore = fp"{root}/.gitignore"
      return Err(fail(f"{relative(repo, location)}: no SKILL.md; add it, put standing orders for an agent under commissions/, or ignore a harness-owned directory in {relative(repo, ignore)}"))
    }
    candidates = candidates.push(location)
  }
  var selected: List[Path] = []
  var targets: List[Str] = []
  for location in candidates {
    let target = location.resolve()?
    if location.basename() == target.basename() { selected = selected.push(location); targets = targets.push(target.display()) }
  }
  for location in candidates {
    let target = location.resolve()?.display()
    if target not in targets { selected = selected.push(location); targets = targets.push(target) }
  }
  selected = selected |> sort()
  var skills: List[Skill] = []
  for location in selected {
    let id = location.basename()
    let file = fp"{location}/SKILL.md"
    let text = file.read_text()?
    let lines = text.split("\n")
    if lines[0] != "---" { return Err(fail(f"{relative(repo, file)}:1: expected frontmatter")) }
    var end = 1
    while end < lines.len() and lines[end] != "---" { end = end + 1 }
    if end == lines.len() { return Err(fail(f"{relative(repo, file)}:1: unterminated frontmatter")) }
    let front = lines[1..end]
    var fields: Map[Str] = {}
    var metadata = false
    let top = regex.compile(r"^([\w-]+): (.+)$")?
    let nested = regex.compile(r"""^  ([\w./-]+): "([^"]*)"$""")?
    for i in range(front.len()) {
      let line = front[i]
      if line == "metadata:" {
        if "metadata" in fields { return Err(fail(f"{relative(repo, file)}:{i + 2}: duplicate metadata")) }
        fields["metadata"] = ""
        metadata = true
        continue
      }
      let indented = metadata and line.starts_with(" ")
      let parts = if indented { nested.captures(line) } else { top.captures(line) }
      if parts.len() == 0 { return Err(fail(f"{relative(repo, file)}:{i + 2}: invalid frontmatter")) }
      let key = if indented { "metadata." + parts[1] } else { parts[1] }
      let value = parts[2]
      if !line.starts_with(" ") {
        metadata = false
        if regex.compile(r"^[\[\]{},|>&*!%@`]")?.matches(value) or regex.compile(r"""^['"].*[^'"]$""")?.matches(value) {
          return Err(fail(f"{relative(repo, file)}:{i + 2}: invalid scalar"))
        }
      }
      if key in fields { return Err(fail(f"{relative(repo, file)}:{i + 2}: duplicate {key}")) }
      fields[key] = value
    }
    let raw = fields.get("description") ?? ""
    var description = raw
    if raw.starts_with("\"") and raw.ends_with("\"") { description = json.decode(raw)?.require(Str)? }
    if raw.starts_with("'") and raw.ends_with("'") { description = raw.byte_slice(1, raw.byte_len() - 2).replace("''", with: "'") }
    let flag = fields.get("disable-model-invocation") ?? ""
    if flag != "" and flag != "true" { return Err(fail(f"{relative(repo, file)}: invalid disable-model-invocation")) }
    if (fields.get("name") ?? "") != id { return Err(fail(f"{relative(repo, file)}: name does not match directory: {id}")) }
    if description == "" { return Err(fail(f"{relative(repo, file)}: missing description")) }
    let yaml_file = fp"{location}/agents/openai.yaml"
    skills = skills.push(Skill(id: id, description: description, invocation: if "disable-model-invocation" in fields { .Explicit } else { .Auto }, location: file, yaml_file: yaml_file, text: text, front: front, body: lines[end + 1..].join(separator: "\n"), yaml: read_optional(yaml_file)?, digest: hash.sha256(file)?.hex(), resolved: file.resolve()?))
  }
  Ok(skills)
}

proc references(skill: Skill, root: Path) -> Result[List[Str], Error] {
  var refs: List[Str] = []
  let links = regex.compile(r"\]\(([^\s)]+)(?:\s+[^)]*)?\)")?
  let external = regex.compile(r"(?i)^(?:[a-z]+:|/)")?
  for found in links.find(skill.body) {
    let target = links.captures(found.text)[1].split("#")[0]
    if target == "" or external.matches(target) { continue }
    let dest = fp"{skill.location.dirname()}/{target.percent_decode()?}".normalize()
    if !dest.starts_with(root.normalize()) { continue }
    let parts = dest.relative_to(root).display().split("/")
    if parts[0] != skill.id and parts[0] not in refs { refs = refs.push(parts[0]) }
  }
  var column = -1
  let codes = regex.compile(r"`([^`]+)`")?
  let separator = regex.compile(r"^[-: ]+$")?
  for line in skill.body.split("\n") {
    if !line.starts_with("|") { column = -1; continue }
    let parts = line.split("|")
    let cells = [cell.trim() for cell in parts[1..parts.len() - 1]]
    for i in range(cells.len()) { if cells[i] == "Skill" { column = i } }
    if "Skill" in cells { continue }
    if column < 0 or column >= cells.len() { continue }
    if separator.matches(cells[column]) { continue }
    for found in codes.find(cells[column]) {
      let id = codes.captures(found.text)[1]
      if id not in refs { refs = refs.push(id) }
    }
  }
  Ok(refs |> sort())
}
proc outputs(repo: Path, skill: Skill) -> Result[List[Output], Error] {
  let explicit = skill.invocation == .Explicit
  var front: List[Str] = []
  var metadata = false
  var found = false
  for line in skill.front {
    if line == "metadata:" { metadata = true }
    if line.starts_with("  opencode/autoinvoke: ") {
      found = true
      if explicit { front = front.push("  opencode/autoinvoke: \"false\"") }
    } else { front = front.push(line) }
  }
  if explicit and !found {
    if !metadata { front = front + ["metadata:", "  opencode/autoinvoke: \"false\""] } else {
      var updated: List[Str] = []
      for line in front {
        updated = updated.push(line)
        if line == "metadata:" { updated = updated.push("  opencode/autoinvoke: \"false\"") }
      }
      front = updated
    }
  } else {
    var updated: List[Str] = []
    for i in range(front.len()) {
      if front[i] == "metadata:" and (i + 1 == front.len() or !front[i + 1].starts_with("  ")) { continue }
      updated = updated.push(front[i])
    }
    front = updated
  }
  let text = (["---"] + front + ["---", skill.body]).join(separator: "\n")
  let yaml = skill.yaml ?? ""
  let lines = if yaml == "" { [] } else { yaml.split("\n") }
  let top = regex.compile(r"^([a-zA-Z_][\w-]*):$")?
  let child = regex.compile(r"""^  ([a-zA-Z_][\w-]*): (true|false|"(?:[^"\\]|\\["\\/bfnrt]|\\u[0-9a-fA-F]{4})*")$""")?
  var section = ""
  var sections: List[Str] = []
  var keys: List[Str] = []
  for i in range(lines.len()) {
    let line = lines[i]
    if line == "" { continue }
    let t = top.captures(line)
    let c = child.captures(line)
    if t.len() > 0 {
      section = t[1]
      keys = []
      if section in sections { return Err(fail(f"{relative(repo, skill.yaml_file)}:{i + 1}: duplicate key {section}")) }
      sections = sections.push(section)
    } else if c.len() > 0 and section != "" {
      if c[1] in keys { return Err(fail(f"{relative(repo, skill.yaml_file)}:{i + 1}: duplicate key {c[1]}")) }
      keys = keys.push(c[1])
      if section == "policy" and c[1] == "allow_implicit_invocation" and c[2] != "true" and c[2] != "false" {
        return Err(fail(f"{relative(repo, skill.yaml_file)}:{i + 1}: invalid invocation value"))
      }
    } else { return Err(fail(f"{relative(repo, skill.yaml_file)}:{i + 1}: unsupported YAML layout")) }
  }
  var rendered: List[Str] = []
  var policy = false
  var policy_found = false
  var invocation_found = false
  var policy_lines: List[Str] = []
  for line in lines {
    if line == "policy:" { policy = true; policy_found = true; continue }
    if policy and line != "" and !line.starts_with("  ") {
      if explicit and !invocation_found { policy_lines = policy_lines + ["  allow_implicit_invocation: false"] }
      if policy_lines.len() > 0 { rendered = rendered + ["policy:"] + policy_lines }
      policy = false
    }
    if policy {
      if line.starts_with("  allow_implicit_invocation: ") {
        invocation_found = true
        if explicit { policy_lines = policy_lines.push("  allow_implicit_invocation: false") }
      } else if line != "" { policy_lines = policy_lines.push(line) }
    } else { rendered = rendered.push(line) }
  }
  if policy {
    if explicit and !invocation_found { policy_lines = policy_lines + ["  allow_implicit_invocation: false"] }
    if policy_lines.len() > 0 { rendered = rendered + ["policy:"] + policy_lines }
    if lines.len() > 0 and lines[lines.len() - 1] == "" { rendered = rendered.push("") }
  } else if !policy_found and explicit {
    if rendered.len() > 0 and rendered[rendered.len() - 1] == "" { rendered = rendered[0..rendered.len() - 1] }
    rendered = rendered + ["policy:", "  allow_implicit_invocation: false", ""]
  }
  let new_yaml = rendered.join(separator: "\n")
  Ok([Output(location: skill.location, old: skill.text, content: text), Output(location: skill.yaml_file, old: skill.yaml, content: if new_yaml.trim() == "" { null } else { new_yaml })])
}
proc location_of(repo: Path, skill: Skill) -> Str {
  if skill.resolved.starts_with(repo) { relative(repo, skill.resolved) } else { relative(repo, skill.location) }
}
proc encoded_refs(ids: List[Str], indent: Str) -> Result[Str, Error] {
  if ids.len() == 0 { return Ok("[]") }
  let values = [indent + "  " + json.encode(id)? for id in ids]
  Ok("[\n" + values.join(separator: ",\n") + "\n" + indent + "]")
}
proc encoded_skill(repo: Path, skill: Skill, refs: List[Str], indent: Str) -> Result[Str, Error] {
  let prefix = indent + "  "
  let fields = [prefix + "\"id\": " + json.encode(skill.id)?, prefix + "\"description\": " + json.encode(skill.description)?, prefix + "\"invocation\": " + json.encode(invocation_text(skill.invocation))?, prefix + "\"path\": " + json.encode(location_of(repo, skill))?, prefix + "\"body\": " + json.encode(skill.body)?, prefix + "\"references\": " + encoded_refs(refs, prefix)?, prefix + "\"sha256\": " + json.encode(skill.digest)?]
  Ok("{\n" + fields.join(separator: ",\n") + "\n" + indent + "}")
}
proc drive(repo: Path, argv: List[Str]) -> Result[Int, Error] {
  if argv.len() == 0 { return Err(fail("usage: skills.sh <list|show|refs|check|generate> [id] [--json|--check] [--root DIR]")) }
  let command: Action = match argv[0] {
    "list" => .ListSkills
    "show" => .ShowSkill
    "refs" => .ListReferences
    "check" => .CheckSkills
    "generate" => .GenerateAdapters
    else => { return Err(fail("usage: skills.sh <list|show|refs|check|generate> [id] [--json|--check] [--root DIR]")) }
  }
  var root = fp"{repo}/dotfiles/base/.agents/skills"
  var words: List[Str] = []
  var as_json = false
  var check_only = false
  var i = 1
  while i < argv.len() {
    let word = argv[i]
    if word == "--root" {
      if i + 1 == argv.len() { return Err(fail("missing root")) }
      let name = argv[i + 1]
      root = if name.starts_with("/") { Path(name).normalize() } else { fp"{repo}/{name}".normalize() }
      i = i + 2
    } else {
      if word == "--json" { as_json = true } else if word == "--check" { check_only = true } else { words = words.push(word) }
      i = i + 1
    }
  }
  let listing: List[Action] = [.ListSkills, .ShowSkill, .ListReferences]
  let singular: List[Action] = [.ShowSkill, .ListReferences]
  if (as_json and command not in listing) or (check_only and command != .GenerateAdapters) or words.len() != (if command in singular { 1 } else { 0 }) {
    return Err(fail("usage: skills.sh <list|show|refs|check|generate> [id] [--json|--check] [--root DIR]"))
  }
  let skills = parse(repo, root)?
  let ids = [skill.id for skill in skills]
  if command in listing {
    if words.len() > 0 and words[0] not in ids { return Err(fail(f"unknown skill: {words[0]}")) }
    let selected = if words.len() == 0 { skills } else { [skill for skill in skills if skill.id == words[0]] }
    if command == .ShowSkill {
      let skill = selected[0]
      let refs = [id for id in references(skill, root)? if id in ids]
      if as_json { print (encoded_skill(repo, skill, refs, "")?) } else { print f"{location_of(repo, skill)} ({invocation_text(skill.invocation)})\n{skill.body}" }
    } else if command == .ListSkills {
      if as_json {
        var rows: List[Str] = []
        for skill in selected { rows = rows.push("  " + encoded_skill(repo, skill, [id for id in references(skill, root)? if id in ids], "  ")?) }
        print (if rows.len() == 0 { "[]" } else { "[\n" + rows.join(separator: ",\n") + "\n]" })
      } else { for skill in selected { print f"{skill.id}\t{invocation_text(skill.invocation)}\t{location_of(repo, skill)}" } }
    } else {
      let wanted = references(selected[0], root)?
      let refs = [skill for skill in skills if skill.id in wanted]
      if as_json {
        var rows: List[Str] = []
        for skill in refs {
          rows = rows.push("  {\n    \"id\": " + json.encode(skill.id)? + ",\n    \"path\": " + json.encode(location_of(repo, skill))? + ",\n    \"invocation\": " + json.encode(invocation_text(skill.invocation))? + ",\n    \"description\": " + json.encode(skill.description)? + "\n  }")
        }
        print (if rows.len() == 0 { "[]" } else { "[\n" + rows.join(separator: ",\n") + "\n]" })
      } else { for skill in refs { print f"{skill.id}\t{invocation_text(skill.invocation)}\t{location_of(repo, skill)}" } }
    }
    return Ok(0)
  }
  var rendered: List[Output] = []
  for skill in skills { rendered = rendered + outputs(repo, skill)? }
  let changed = [out for out in rendered if out.old != out.content]
  if command == .GenerateAdapters {
    if check_only {
      for out in changed { eprint f"stale adapter: {relative(repo, out.location)}" }
      return Ok(if changed.len() > 0 { 1 } else { 0 })
    }
    for out in rendered {
      if read_optional(out.location)? != out.old { return Err(fail(f"input changed: {relative(repo, out.location)}")) }
    }
    for out in changed {
      if let content = out.content { out.location.dirname().mkdir(parents: true)?; out.location.write(content)? } else { out.location.remove()? }
      print f"{relative(repo, out.location)}"
    }
    return Ok(0)
  }
  let mdtool = fp"{repo}/dotfiles/base/.local/bin/mdtool"
  let commands = (run.text $mdtool commands)?.trim().split("\n")
  var known = ids
  if root != fp"{repo}/dotfiles/base/.agents/skills" { known = known + [skill.id for skill in parse(repo, fp"{repo}/dotfiles/base/.agents/skills")?] }
  let pointers = regex.compile(r"(?:\(|;\s)use ([a-z][a-z0-9-]*)")?
  let subcommands = regex.compile(r"`mdtool ([a-z][a-z-]*)")?
  let trigger = regex.compile(r"^(Use|Apply) when\b")?
  let report = regex.compile(r"(?m)^\*\*Report:\*\*")?
  let test = regex.compile(r"(?m)^\*\*The test:\*\*")?
  let valid_id = regex.compile(r"^[a-z0-9][a-z0-9-]*$")?
  var bad = false
  for skill in skills {
    if !valid_id.matches(skill.id) { eprint f"{skill.id}: invalid skill ID (expected [a-z0-9][a-z0-9-]*)"; bad = true }
    let description = skill.description
    let skip = description.split("Skip")
    if skip.len() > 1 {
      let tail = skip[1..].join(separator: "Skip")
      for found in pointers.find(tail) {
        let id = pointers.captures(found.text)[1]
        if id not in known { eprint f"{skill.id}: skip pointer names unknown skill: {id}"; bad = true }
      }
    }
    if skill.invocation == .Auto and skip.len() == 1 { eprint f"{skill.id}: auto skill has no Skip clause"; bad = true }
    if skill.invocation == .Explicit and trigger.matches(description) { eprint f"{skill.id}: explicit skill description names a situation the gate never lets it load for; start with \"Use for /{skill.id}\""; bad = true }
    for id in references(skill, root)? { if id not in ids { eprint f"{skill.id}: unknown referenced skill: {id}"; bad = true } }
    for found in subcommands.find(skill.text) {
      let name = subcommands.captures(found.text)[1]
      if name not in commands { eprint f"{skill.id}: unknown mdtool command: {name}"; bad = true }
    }
    if skill.id not in ["orchestrate", "ultrareview"] and skill.text.byte_len() > 8000 { print f"warning: {skill.id} is over 8000 bytes" }
    if !report.matches(skill.text) { print f"warning: {skill.id} has no closing **Report:**" }
    if !test.matches(skill.text) { print f"warning: {skill.id} has no closing **The test:**" }
  }
  for out in changed { eprint f"stale adapter: {relative(repo, out.location)}"; bad = true }
  if root == fp"{repo}/dotfiles/base/.agents/skills" {
    var skill_col = -1
    var mode_col = -1
    let code = regex.compile(r"^`([^` ]+)")?
    for line in fp"{repo}/SKILLS.md".read_text()?.split("\n") {
      if !line.starts_with("|") { skill_col = -1; continue }
      let parts = line.split("|")
      let cells = [cell.trim() for cell in parts[1..parts.len() - 1]]
      if "Skill" in cells and "Mode" in cells {
        for j in range(cells.len()) { if cells[j] == "Skill" { skill_col = j }; if cells[j] == "Mode" { mode_col = j } }
        continue
      }
      if skill_col < 0 or skill_col >= cells.len() or mode_col >= cells.len() { continue }
      let found = code.captures(cells[skill_col])
      if found.len() > 0 {
        for skill in skills { if skill.id == found[1] and cells[mode_col].lower() != invocation_text(skill.invocation) { eprint f"SKILLS.md: mode mismatch: {skill.id}"; bad = true } }
      }
    }
  }
  Ok(if bad { 1 } else { 0 })
}
let repo = process.script_path()?.resolve()?.dirname().dirname().dirname()
match drive(repo, args) {
  Ok(code) => exit code
  Err(failure) => { eprint f"{failure.message}"; exit 1 }
}
