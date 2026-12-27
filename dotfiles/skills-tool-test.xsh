use xsh_test as t

let repo = p".".resolve()?
let cli = fp"{repo}/tools/skills/skills.sh"
let original = "---\nname: alpha\ndescription: \"Use it. Skip other work.\"\nmetadata:\n  opencode/slash: \"true\"\n---\n\n**Report:** Done.\n"

proc invoke(words: List[Str]) -> Result[t.Run, Error] {
  t.exec(["sh", cli.display()] + words, repo)
}
proc in_root(command: Str, root: Path, extra: List[Str] = []) -> Result[t.Run, Error] {
  invoke([command] + extra + ["--root", root.display()])
}
proc status(result: t.Run, expected: Int) -> Result[Unit, Error] {
  t.same_int(result.err, result.code, expected)
}
proc cases(root: Path) -> Result[Unit, Error] {
  let skill = fp"{root}/alpha"
  let file = fp"{skill}/SKILL.md"
  let adapter = fp"{skill}/agents/openai.yaml"
  skill.mkdir(parents: true)?
  file.write(original)?
  file.write(original.replace("metadata:", with: "disable-model-invocation: true\nmetadata:"))?
  status(in_root("generate", root)?, 0)?
  t.has("opencode adapter", file.read_text()?, "  opencode/autoinvoke: \"false\"")?
  t.same("codex adapter", adapter.read_text()?, "policy:\n  allow_implicit_invocation: false\n")?
  status(in_root("generate", root, ["--check"])?, 0)?
  adapter.write("policy:\n  allow_implicit_invocation: true\n")?
  status(in_root("check", root)?, 1)?
  status(in_root("generate", root, ["--check"])?, 1)?
  t.has("check preserves input", adapter.read_text()?, "true")?
  file.write(file.read_text()?.replace("disable-model-invocation: true\n", with: ""))?
  status(in_root("generate", root)?, 0)?
  t.same("auto restored", file.read_text()?, original)?
  t.expect(!adapter.exists()?, "auto adapter removed")?
  status(in_root("generate", root, ["--check"])?, 0)?
  file.write(original.replace("description: \"Use it. Skip other work.\"", with: "description: 'Open the café''s menu. Skip other work.'"))?
  t.has("accented description", in_root("list", root, ["--json"])?.out, "\"description\": \"Open the café's menu. Skip other work.\"")?
  file.write(original.replace("metadata:", with: "metadata:\n    nested: bad"))?
  let invalid = in_root("check", root)?
  status(invalid, 1)?
  t.has("invalid frontmatter line", invalid.err, "SKILL.md:5:")?
  file.write(original + "\n| Task | Skill |\n| --- | --- |\n| x | `missing` |\n")?
  let missing = in_root("check", root)?
  status(missing, 1)?
  t.has("missing reference", missing.err, "unknown referenced skill: missing")?
  file.write(original + "\nUse `mdtool nonexistent`.\n")?
  let unknown = in_root("check", root)?
  status(unknown, 1)?
  t.has("unknown mdtool command", unknown.err, "unknown mdtool command: nonexistent")?
  file.write(original.replace("description: \"Use it. Skip other work.\"", with: "description: \"Use when asked.\"\ndisable-model-invocation: true"))?
  status(in_root("generate", root)?, 0)?
  let trigger = in_root("check", root)?
  status(trigger, 1)?
  t.has("explicit trigger", trigger.err, "explicit skill description names a situation")?
  file.write(file.read_text()?.replace("Use when asked.", with: "Use for /alpha when asked."))?
  status(in_root("check", root)?, 0)?
  file.write(original.replace("Skip other work.", with: "Skip other work (use beta); use gamma."))?
  adapter.remove()?
  let pointers = in_root("check", root)?
  status(pointers, 1)?
  t.has("skip beta", pointers.err, "unknown skill: beta")?
  t.has("skip gamma", pointers.err, "unknown skill: gamma")?
  file.write(original.replace("metadata:", with: "disable-model-invocation: true\nmetadata:"))?
  adapter.write("policy:\n\n  allow_implicit_invocation: true\n")?
  status(in_root("generate", root)?, 0)?
  t.same("blank policy lines", adapter.read_text()?, "policy:\n  allow_implicit_invocation: false\n")?
  adapter.write("policy:\n  before: true\n  allow_implicit_invocation: true\n  after: true\n")?
  status(in_root("generate", root)?, 0)?
  t.same("policy key order", adapter.read_text()?, "policy:\n  before: true\n  allow_implicit_invocation: false\n  after: true\n")?
  for bad in ["policy:\n  allow_implicit_invocation: false\n  allow_implicit_invocation: true\n", "policy: {allow_implicit_invocation: true}\n"] {
    adapter.write(bad)?
    for command in ["check", "generate"] {
      let result = in_root(command, root)?
      status(result, 1)?
      t.has("yaml error", result.err, "openai.yaml:")?
      t.same("yaml untouched", adapter.read_text()?, bad)?
    }
  }
  adapter.remove()?
  file.write(original)?
  let first = in_root("list", root, ["--json"])?
  status(first, 0)?
  let rows = json.decode(first.out)?.require(List[Any])?
  let record = rows[0].require(Map[Any])?
  let first_digest = record.get("sha256")?.require(Str)?
  t.same("file digest", first_digest, "4c803c4ee96c1310234b3b8027bb0a72fc5303b8d46768e3bc779eaacc755a9b")?
  file.write(original + "changed\n")?
  let second = in_root("list", root, ["--json"])?
  let later = json.decode(second.out)?.require(List[Any])?[0].require(Map[Any])?.get("sha256")?.require(Str)?
  t.expect(first_digest != later, "digest must change with bytes")?
  let warning = in_root("check", root)?
  status(warning, 0)?
  t.has("missing test marker", warning.out, "warning: alpha has no closing **The test:**")?
  file.write(original.replace("**Report:**", with: "**The test:** Done.\n\n**Report:**"))?
  t.lacks("present test marker", in_root("check", root)?.out, "The test")?
  Ok()
}
proc links(root: Path) -> Result[Unit, Error] {
  let alpha = fp"{root}/alpha"
  let beta = fp"{root}/beta"
  alpha.mkdir(parents: true)?
  beta.mkdir()?
  fp"{alpha}/SKILL.md".write(original + "\n[beta](../beta/SKILL.md)\n")?
  fp"{beta}/SKILL.md".write("---\nname: beta\ndescription: Explicit\ndisable-model-invocation: true\n---\n\n**Report:** Done.\n")?
  status(in_root("generate", root)?, 0)?
  status(in_root("check", root)?, 0)?
  let refs = in_root("refs", root, ["alpha", "--json"])?
  status(refs, 0)?
  t.has("reference invocation", refs.out, "\"invocation\": \"explicit\"")?
  let installed = fp"{root}/installed"
  installed.mkdir()?
  fp"{installed}/alpha".symlink(to: alpha)?
  fp"{installed}/alias".symlink(to: alpha)?
  let list = in_root("list", installed, ["--json"])?
  status(list, 0)?
  t.same_int("deduplicated links", json.decode(list.out)?.require(List[Any])?.len(), 1)?
  fp"{alpha}/SKILL.md".write("invalid\n")?
  let invalid = in_root("check", installed)?
  status(invalid, 1)?
  t.has("linked invalid", invalid.err, "expected frontmatter")?
  fp"{installed}/broken".symlink(to: fp"{root}/missing")?
  let dangling = in_root("check", installed)?
  status(dangling, 1)?
  t.has("dangling link", dangling.err, "broken")?
  Ok()
}
proc foreign(root: Path) -> Result[Unit, Error] {
  root.mkdir(parents: true)?
  status(t.exec(["git", "init", "-q", root.display()], repo)?, 0)?
  fp"{root}/alpha".mkdir()?
  fp"{root}/alpha/SKILL.md".write(original)?
  fp"{root}/synced/bundle/docx".mkdir(parents: true)?
  fp"{root}/synced/bundle/docx/SKILL.md".write("foreign\n")?
  let stray = in_root("check", root)?
  status(stray, 1)?
  t.has("foreign dir", stray.err, "synced: no SKILL.md")?
  fp"{root}/.gitignore".write("/synced/\n")?
  fp"{root}/river/commissions".mkdir(parents: true)?
  fp"{root}/river/commissions/order.md".write("order\n")?
  let ignored = in_root("list", root, ["--json"])?
  status(ignored, 0)?
  t.same_int("ignored and commission dirs", json.decode(ignored.out)?.require(List[Any])?.len(), 1)?
  fp"{root}/river/commissions".rename(to: fp"{root}/river/orders")?
  let renamed = in_root("check", root)?
  status(renamed, 1)?
  t.has("dir without commissions", renamed.err, "river: no SKILL.md")
}
proc identifiers(root: Path) -> Result[Unit, Error] {
  for id in ["ä", "Upper", "0-start", "a-b"] {
    let dir = fp"{root}/{id}"
    dir.mkdir(parents: true)?
    fp"{dir}/SKILL.md".write(f"---\nname: {id}\ndescription: \"Use it. Skip other work.\"\n---\n\n**Report:** Done.\n")?
  }
  let checked = in_root("check", root)?
  status(checked, 1)?
  t.has("non-ASCII ID", checked.err, "ä: invalid skill ID")?
  t.has("uppercase ID", checked.err, "Upper: invalid skill ID")?
  t.lacks("digit prefix", checked.err, "0-start: invalid skill ID")?
  t.lacks("hyphen", checked.err, "a-b: invalid skill ID")?
  let listed = in_root("list", root, ["--json"])?
  status(listed, 0)?
  let rows = json.decode(listed.out)?.require(List[Any])?
  let ids = [row.require(Map[Any])?.get("id")?.require(Str)? for row in rows]
  t.same("code-point order", ids.join(separator: ","), "0-start,Upper,a-b,ä")
}
proc alphabet_order(root: Path) -> Result[Unit, Error] {
  root.mkdir(parents: true)?
  let first = "0123456789abcdefghijklmnopqrstuvwxyz"
  let rest = "-0123456789abcdefghijklmnopqrstuvwxyz"
  var expected: List[Str] = []
  for i in range(first.byte_len()) {
    let one = first[i..i + 1]
    expected = expected.push(one)
    for j in range(rest.byte_len()) { expected = expected.push(one + rest[j..j + 1]) }
  }
  for id in expected {
    let dir = fp"{root}/{id}"
    dir.mkdir()?
    fp"{dir}/SKILL.md".write(f"---\nname: {id}\ndescription: \"Use it. Skip other work.\"\n---\n")?
  }
  let listed = in_root("list", root, ["--json"])?
  status(listed, 0)?
  let rows = json.decode(listed.out)?.require(List[Any])?
  let actual = [row.require(Map[Any])?.get("id")?.require(Str)? for row in rows]
  t.same("all one- and two-character IDs", actual.join(separator: ","), expected.join(separator: ","))?
  status(in_root("check", root)?, 0)
}
let temp = fs.tempdir()?
defer { temp.close()? }
let root = temp.host_path()?.resolve()?
var failed = 0
if !t.report("adapters, validation and digest", cases(fp"{root}/cases")) { failed += 1 }
if !t.report("references and links", links(fp"{root}/links")) { failed += 1 }
if !t.report("harness-owned directories", foreign(fp"{root}/foreign")) { failed += 1 }
if !t.report("skill identifiers", identifiers(fp"{root}/identifiers")) { failed += 1 }
if !t.report("code-point order across the ID alphabet", alphabet_order(fp"{root}/alphabet")) { failed += 1 }
exit 1 when failed > 0
print "5 cases passed"
