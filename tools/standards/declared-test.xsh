##! Repository declarations in .agents/standards.toml: a declared path selects its standard when it changes or is deleted, through select, gate, explain and check.

error TestError = Failed

type Ran = {code: Int, out: Str, err: Str}
type Repo = {dir: Path, base: Str, standards: Path}

let root = p".".resolve()?
let launcher = fp"{root}/dotfiles/base/.local/bin/standards"

const CONTRACTS = "+++\nname = \"contracts\"\nsummary = \"Contract fixture.\"\n\n[[trigger]]\npaths = [\"*.md\"]\n\n[examples]\nmatch = [\"a.md\"]\n+++\n\n# Contracts\n\n## Code\n\n- Fixture.\n"
const OTHER = "+++\nname = \"other\"\nsummary = \"Other fixture.\"\n\n[[trigger]]\npaths = [\"*.py\"]\n\n[examples]\nmatch = [\"a.py\"]\n+++\n\n# Other\n\n## Code\n\n- Fixture.\n"

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok()
}

proc capture(dir: Path, argv: List[Str]) -> Result[Ran, Error] {
  let result = cd (dir) { run.capture --text @(argv) }?
  Ok(Ran(code: result.status.exit_code() ?? -1, out: result.stdout, err: result.stderr))
}

proc git(repo: Path, argv: List[Str]) -> Result[Str, Error] {
  let ran = capture(repo, ["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false",
                           "-c", "core.hooksPath=/dev/null"] + argv)?
  expect(ran.code == 0, f"git {argv.join(separator: " ")}: {ran.err}")?
  Ok(ran.out.trim())
}

proc standards(repo: Repo, argv: List[Str]) -> Result[Ran, Error] {
  capture(repo.dir, ["/bin/sh", launcher.display(), "--dir", repo.standards.display()] + argv)
}

proc declare(repo: Repo, standard: Str, paths: List[Str]) -> Result[Unit, Error] {
  fp"{repo.dir}/.agents".mkdir(parents: true)?
  fp"{repo.dir}/.agents/standards.toml".write(f"[[select]]\nstandard = \"{standard}\"\npaths = {json.encode(paths)?}\n")?
  Ok()
}

proc fresh(scratch: Path, name: Str, declared: List[Str]) -> Result[Repo, Error] {
  let dir = fp"{scratch}/{name}"
  let rules = fp"{scratch}/{name}-standards"
  rules.mkdir(parents: true)?
  fp"{rules}/contracts.md".write(CONTRACTS)?
  fp"{rules}/other.md".write(OTHER)?
  fp"{dir}/src".mkdir(parents: true)?
  let _ = git(dir, ["init", "-q", "-b", "main"])?
  fp"{dir}/src/policy.rs".write("pub const LIMIT: u32 = 3;\n")?
  fp"{dir}/src/other.rs".write("pub fn other() {}\n")?
  let unborn = Repo(dir: dir, base: "", standards: rules)
  if declared.len() > 0 { declare(unborn, "contracts", declared)? }
  let _ = git(dir, ["add", "."])?
  let _ = git(dir, ["commit", "-qm", "base"])?
  Ok(Repo(dir: dir, base: git(dir, ["rev-parse", "HEAD"])?, standards: rules))
}

proc selected_files(ran: Ran) -> Result[List[Str], Error] {
  expect(ran.code == 0, f"select failed: {ran.err}")?
  var files: List[Str] = []
  for item in json.decode(ran.out)?.require(List[Any])? {
    let row = item.require(Map[Any])?
    if row["name"].require(Str)? != "contracts" { continue }
    for reason in row["reasons"].require(List[Any])? {
      let fields = reason.require(Map[Any])?
      let mark = if "deleted" in fields { " (deleted)" } else { "" }
      files = files.push(fields["file"].require(Str)? + mark)
    }
  }
  Ok(files)
}

proc an_undeclared_code_change_selects_nothing(scratch: Path) -> Result[Unit, Error] {
  let repo = fresh(scratch, "undeclared", [])?
  fp"{repo.dir}/src/policy.rs".write("pub const LIMIT: u32 = 4;\n")?
  let ran = standards(repo, ["select", "--base", repo.base])?
  expect(ran.code == 0 and ran.out == "", f"expected no standard, got exit {ran.code}: {ran.out}{ran.err}")
}

proc a_declared_code_change_selects_its_standard(scratch: Path) -> Result[Unit, Error] {
  let repo = fresh(scratch, "declared", ["src/policy.rs"])?
  fp"{repo.dir}/src/other.rs".write("pub fn other() { }\n")?
  let quiet = standards(repo, ["select", "--base", repo.base])?
  expect(quiet.code == 0 and quiet.out == "", f"an undeclared path selected: {quiet.out}{quiet.err}")?
  fp"{repo.dir}/src/policy.rs".write("pub const LIMIT: u32 = 4;\n")?
  let ran = standards(repo, ["select", "--base", repo.base])?
  expect(ran.code == 0, ran.err)?
  expect("src/policy.rs: trigger 2 (declared in .agents/standards.toml): paths src/policy.rs" in ran.out, f"declared trigger missing: {ran.out}")?
  expect(!("other\t" in ran.out), f"an unrelated standard was selected: {ran.out}")
}

proc deleting_a_declared_path_selects_it(scratch: Path) -> Result[Unit, Error] {
  let repo = fresh(scratch, "deleted", ["src/policy.rs"])?
  let _ = git(repo.dir, ["rm", "-q", "src/other.rs"])?
  expect(selected_files(standards(repo, ["select", "--base", repo.base, "--json"])?)?.len() == 0, "an undeclared deletion selected the standard")?
  let _ = git(repo.dir, ["rm", "-q", "src/policy.rs"])?
  let files = selected_files(standards(repo, ["select", "--base", repo.base, "--json"])?)?
  expect(files == ["src/policy.rs (deleted)"], f"expected the deleted declared path, got {json.encode(files)?}")
}

proc dropping_a_declaration_is_still_reviewed(scratch: Path) -> Result[Unit, Error] {
  let repo = fresh(scratch, "dropped", ["src/policy.rs"])?
  declare(repo, "contracts", ["src/other.rs"])?
  fp"{repo.dir}/src/policy.rs".write("pub const LIMIT: u32 = 99;\n")?
  let files = selected_files(standards(repo, ["select", "--base", repo.base, "--json"])?)?
  expect(".agents/standards.toml" in files and "src/policy.rs" in files, f"base declaration or the declaration change was not selected: {json.encode(files)?}")
}

proc an_unknown_standard_fails_loudly(scratch: Path) -> Result[Unit, Error] {
  let repo = fresh(scratch, "unknown", [])?
  declare(repo, "nope", ["src/policy.rs"])?
  let ran = standards(repo, ["select", "--base", repo.base])?
  expect(ran.code == 2 and "select 1: unknown standard 'nope'" in ran.err, f"expected exit 2 naming the standard, got {ran.code}: {ran.err}")
}

proc check_rejects_a_stale_declaration(scratch: Path) -> Result[Unit, Error] {
  let repo = fresh(scratch, "stale", ["src/missing.rs"])?
  let stale = standards(repo, ["check"])?
  expect(stale.code == 1 and "contracts: 'src/missing.rs' matches no tracked file" in stale.err, f"stale declaration passed: {stale.code} {stale.out}{stale.err}")?
  declare(repo, "contracts", ["src/policy.rs", "src/*.rs"])?
  let _ = git(repo.dir, ["add", "."])?
  let ran = standards(repo, ["check"])?
  expect(ran.code == 0 and ran.out == "2 standards ok\n", f"a current declaration failed: {ran.code} {ran.out}{ran.err}")
}

proc gate_reviews_a_committed_deletion(scratch: Path) -> Result[Unit, Error] {
  let repo = fresh(scratch, "gate", ["src/policy.rs"])?
  let _ = git(repo.dir, ["rm", "-q", "src/policy.rs"])?
  let _ = git(repo.dir, ["commit", "-qm", "drop the policy"])?
  let ran = standards(repo, ["gate", "--base", repo.base, "--json"])?
  expect(ran.code == 0, f"gate failed: {ran.err}")?
  let result = json.decode(ran.out)?.require(Map[Any])?
  let names = result["standards"].require(List[Str])?
  let worktree = result["worktree"].require(Str) ?? ""
  if worktree != "" { let _ = git(repo.dir, ["worktree", "remove", "--force", worktree])? }
  expect(names == ["contracts"], f"gate selected {json.encode(names)?}")
}

proc explain_names_the_declaration(scratch: Path) -> Result[Unit, Error] {
  let repo = fresh(scratch, "explain", ["src/policy.rs"])?
  let ran = standards(repo, ["explain", "src/policy.rs"])?
  expect(ran.code == 0 and "contracts trigger 2 (declared in .agents/standards.toml): selects (paths src/policy.rs)" in ran.out, f"explain: {ran.out}{ran.err}")
}

let scratch = fs.tempdir()?
let base = scratch.host_path()?
var failed = 0
let cases = ["an-undeclared-code-change-selects-nothing", "a-declared-code-change-selects-its-standard", "deleting-a-declared-path-selects-it",
             "dropping-a-declaration-is-still-reviewed", "an-unknown-standard-fails-loudly", "check-rejects-a-stale-declaration",
             "gate-reviews-a-committed-deletion", "explain-names-the-declaration"]
for name in cases {
  let outcome = match name {
    "an-undeclared-code-change-selects-nothing" => an_undeclared_code_change_selects_nothing(base)
    "a-declared-code-change-selects-its-standard" => a_declared_code_change_selects_its_standard(base)
    "deleting-a-declared-path-selects-it" => deleting_a_declared_path_selects_it(base)
    "dropping-a-declaration-is-still-reviewed" => dropping_a_declaration_is_still_reviewed(base)
    "an-unknown-standard-fails-loudly" => an_unknown_standard_fails_loudly(base)
    "check-rejects-a-stale-declaration" => check_rejects_a_stale_declaration(base)
    "gate-reviews-a-committed-deletion" => gate_reviews_a_committed_deletion(base)
    "explain-names-the-declaration" => explain_names_the_declaration(base)
    else => Err(TestError.Failed(f"no case named {name}"))
  }
  match outcome {
    Ok(_) => print f"PASS {name}"
    Err(failure) => {
      print f"FAIL {name}: {failure.message}"
      failed += 1
    }
  }
}
scratch.close()?
exit 1 when failed > 0
print f"{cases.len()} cases passed"
