use skill_fixtures
use xsh_test

type Scoring = {repo: Path, baseline: Str}
type Mutation = {name: Str}

let root = p".".resolve()?
let checker = fp"{root}/tools/skills/skills.sh"
let mdtool = fp"{root}/dotfiles/base/.local/bin/mdtool"
let fixture_tool = fp"{root}/dotfiles/skill-evals/fixtures.sh"
let eval_runner = fp"{root}/dotfiles/skill-evals/run.sh"
let verify_skill = fp"{root}/.agents/skills/verify-usr"
let verify_helper = fp"{verify_skill}/scripts/links-journey.sh"
let scratch_check = fp"{root}/dotfiles/scratch-check.sh"
let skills_source = fp"{root}/dotfiles/base/.agents/skills"
let python = process.which("python3")?
let explicit_skill = "---\nname: sample\ndescription: Test explicit invocation.\ndisable-model-invocation: true\nmetadata:\n  opencode/slash: \"true\"\n  opencode/autoinvoke: \"false\"\n---\n\n**The test:** the sample is explicit.\n\n**Report:** the sample passed.\n"
let codex_policy = "policy:\n  allow_implicit_invocation: false\n"
let git_identity = ["user.name", "Fixture Evaluator", "user.email", "fixture@example.invalid", "core.filemode", "true", "core.symlinks", "true",
                    "core.excludesFile", "/dev/null"]

pure blocks_removed(text: Str) -> Str {
  let begin = "<!-- policy:begin "
  var rest = text
  var kept = ""
  for _ in range(200) {
    let before = rest.split(begin)[0]
    break when before.byte_len() == rest.byte_len()
    kept = kept + before
    let named = rest[before.byte_len() + begin.byte_len()..rest.byte_len()]
    let name = named.split(" -->")[0]
    let after = named[name.byte_len() + 4..named.byte_len()]
    let end = f"<!-- policy:end {name} -->"
    let inside = after.split(end)[0]
    kept = kept + f"<!-- policy:begin {name} -->{end}"
    rest = after[inside.byte_len() + end.byte_len()..after.byte_len()]
  }
  kept + rest
}

pure wildcard(pattern: Str, text: Str) -> Bool {
  let size = text.byte_len()
  var previous: List[Bool] = [true] + [false for _ in range(size)]
  for column in range(pattern.byte_len()) {
    let symbol = pattern[column..column + 1]
    var current: List[Bool] = if symbol == "*" { [previous[0]] } else { [false] }
    for row in range(size) {
      if symbol == "*" {
        current = current + [current[row] or previous[row + 1]]
      } else {
        current = current + [previous[row] and (symbol == "?" or symbol == text[row..row + 1])]
      }
    }
    previous = current
  }
  previous[size]
}

proc cmd(argv: List[Str], dir: Path = root, overlay: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(argv, dir, overlay: overlay, limit: 300s)
}

proc must(argv: List[Str], dir: Path = root) -> Result[Str, Error] {
  let result = cmd(argv, dir)?
  xsh_test.same_int(f"{json.encode(argv)?} {result.err}", result.code, 0)?
  Ok(result.out)
}

proc git(dir: Path, args: List[Str]) -> Result[Str, Error] {
  Ok(must(["git", "-C", dir.display()] + args)?.trim())
}

proc text_of(location: Path) -> Result[Str, Error] {
  Ok(location.read_text()?)
}

proc ok(result: xsh_test.Run, label: Str = "status") -> Result[Unit, Error] {
  xsh_test.same_int(f"{label}: {result.out}{result.err}", result.code, 0)
}

proc fails(result: xsh_test.Run, label: Str) -> Result[Unit, Error] {
  xsh_test.expect(result.code != 0, f"{label}: expected a failure, got {result.out}{result.err}")
}

proc git_init(repo: Path) -> Result[Unit, Error] {
  repo.mkdir(parents: true)?
  let _ = must(["git", "init", "-q", "--template=", repo.display()])?
  let _ = must(["mkdir", "-p", fp"{repo}/.git/info".display(), fp"{repo}/.git/hooks".display()])?
  Ok()
}

proc excluding_work(repo: Path) -> Result[Unit, Error] {
  fp"{repo}/.git/info/exclude".write(".work/\n")?
  Ok()
}

proc install_fixture_skill(skills: Path) -> Result[Path, Error] {
  let skill = fp"{skills}/sample"
  fp"{skill}/agents".mkdir(parents: true)?
  fp"{skill}/SKILL.md".write(explicit_skill)?
  fp"{skill}/agents/openai.yaml".write(codex_policy)?
  Ok(skill)
}

proc install_journey(repo: Path) -> Result[Path, Error] {
  let helper = fp"{repo}/.agents/skills/verify-usr/scripts/links-journey.sh"
  helper.parent().mkdir(parents: true)?
  let _ = must(["cp", "-p", verify_helper.display(), helper.display()])?
  let check = fp"{repo}/dotfiles/scratch-check.sh"
  check.parent().mkdir(parents: true)?
  let _ = must(["cp", "-p", scratch_check.display(), check.display()])?
  let _ = must(["chmod", "755", check.display()])?
  Ok(helper)
}

proc scoring_repo(parent: Path) -> Result[Scoring, Error] {
  let repo = fp"{parent}/repo"
  git_init(repo)?
  for index in range(git_identity.len() / 2) {
    let _ = git(repo, ["config", git_identity[index * 2], git_identity[index * 2 + 1]])?
  }
  excluding_work(repo)?
  fp"{repo}/src".mkdir()?
  fp"{repo}/src/startup.py".write("start = True\n")?
  fp"{repo}/target-a".write("a\n")?
  fp"{repo}/target-b".write("b\n")?
  let _ = must(["ln", "-s", "target-a", fp"{repo}/link".display()])?
  let _ = git(repo, ["add", "--all"])?
  let _ = git(repo, ["commit", "-m", "test(fixtures): seed scoring repository"])?
  Ok(Scoring(repo: repo, baseline: git(repo, ["rev-parse", "--verify", "HEAD"])?))
}

proc score(repo: Path, baseline: Str, search: Str = "") -> Result[xsh_test.Run, Error] {
  let overlay: Map[Str] = if search.is_empty() { {} } else { xsh_test.single("PATH", search) }
  cmd(["sh", fixture_tool.display(), "score-unchanged", repo.display(), baseline], overlay: overlay)
}

## A repository with one skill and a short contract, for cases about the seeded files rather than the real skill tree.
proc small_source(work: Path) -> Result[Path, Error] {
  let repo = fp"{work}/source"
  git_init(repo)?
  excluding_work(repo)?
  let contract = fp"{repo}/dotfiles/base/.agents/instructions/AGENTS.md"
  contract.parent().mkdir(parents: true)?
  contract.write("# Contract\n")?
  let _ = install_fixture_skill(fp"{repo}/dotfiles/base/.agents/skills")?
  let _ = must(["cp", "-p", scratch_check.display(), fp"{repo}/dotfiles/scratch-check.sh".display()])?
  Ok(repo)
}

proc seeded(source: Path, fixture: Str) -> Result[Path, Error] {
  Ok(skill_fixtures.prepare(source, fixture, "candidate")?)
}

proc prepared(fixture: Str, version: Str) -> Result[Path, Error] {
  let result = cmd(["sh", fixture_tool.display(), "prepare", fixture, "--version", version])?
  ok(result, f"prepare {fixture}")?
  Ok(Path(result.out.trim()))
}

proc discard(location: Path) -> Result[Unit, Error] {
  let _ = cmd(["rm", "-rf", location.display()])?
  Ok()
}

proc evidence_of(out: Str) -> Result[Path, Error] {
  let lines = [line for line in out.lines() if line.starts_with("evidence: ")]
  xsh_test.expect(lines.len() > 0, f"no evidence line in {out}")?
  Ok(Path(lines[0][10..lines[0].byte_len()]))
}

proc journeys(work: Path) -> Result[List[Str], Error] {
  let found = work.glob("verify-usr.*")?
  Ok([entry.display() for entry in found if entry.is_dir()?])
}

proc same_names(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  let extra = [name for name in got if name not in want]
  let missing = [name for name in want if name not in got]
  xsh_test.expect(extra.len() == 0 and missing.len() == 0, f"{label}: unexpected {json.encode(extra)?}, missing {json.encode(missing)?}")
}

proc skill_errors(skill_dir: Path) -> Result[List[Str], Error] {
  let content = text_of(fp"{skill_dir}/SKILL.md")?
  var errors: List[Str] = []
  for hit in rx"scripts/[A-Za-z0-9_.-]+".find(content) {
    let word_before = hit.start > 0 and rx"^[A-Za-z0-9_]$".find(content[hit.start - 1..hit.start]).len() == 1
    if !word_before {
      let helper = fp"{skill_dir}/{hit.text}"
      let executable = helper.exists()? and helper.is_file()? and cmd(["test", "-x", helper.display()])?.code == 0
      if !executable {
        errors = errors + [f"missing or non-executable helper: {hit.text}"]
      }
    }
  }
  Ok(errors)
}

proc changed_skills_reconcile_automatic_and_explicit_host_metadata() -> Result[Unit, Error] {
  for name in ["architect", "review", "blast-radius", "simplify"] {
    let skill = fp"{skills_source}/{name}"
    let content = text_of(fp"{skill}/SKILL.md")?
    xsh_test.lacks(name, content, "disable-model-invocation: true")?
    xsh_test.has(name, content, "opencode/slash: \"true\"")?
    xsh_test.lacks(name, content, "opencode/autoinvoke:")?
    xsh_test.expect(!fp"{skill}/agents/openai.yaml".exists()?, f"{name} carries a Codex policy")?
  }
  for name in ["do", "sleep", "burn-down-the-backlog", "campaign-plan", "campaign-preflight", "campaign-winddown", "vacation",
               "create-verification-skill", "docs-refresh", "double-take", "green", "hillclimb-preflight", "p", "consider",
               "ultrareview", "ultratriage", "yea"] {
    let skill = fp"{skills_source}/{name}"
    let content = text_of(fp"{skill}/SKILL.md")?
    xsh_test.has(name, content, "disable-model-invocation: true")?
    xsh_test.has(name, content, "opencode/autoinvoke: \"false\"")?
    xsh_test.has(name, text_of(fp"{skill}/agents/openai.yaml")?, "allow_implicit_invocation: false")?
  }
  for name in ["p", "consider"] {
    xsh_test.has(name, text_of(fp"{skills_source}/{name}/SKILL.md")?, "opencode/slash: \"true\"")?
  }
  for skill in [verify_skill, fp"{root}/.agents/skills/agent-config-refresh"] {
    let content = text_of(fp"{skill}/SKILL.md")?
    xsh_test.has(skill.display(), content, "disable-model-invocation: true")?
    xsh_test.has(skill.display(), content, "opencode/autoinvoke: \"false\"")?
    xsh_test.has(skill.display(), text_of(fp"{skill}/agents/openai.yaml")?, "allow_implicit_invocation: false")?
  }
  Ok()
}

proc campaign_winddown_publishes_the_handoff_and_parked_branches() -> Result[Unit, Error] {
  let content = text_of(fp"{skills_source}/campaign-winddown/SKILL.md")?
  xsh_test.lacks("winddown", content, "**No push.**")?
  xsh_test.has("winddown", content.lower(), "push the integration branch")?
  xsh_test.has("winddown", content.lower(), "parked lane branch")
}

proc campaign_preflight_does_not_forbid_pushes() -> Result[Unit, Error] {
  let skill = fp"{skills_source}/campaign-preflight"
  for location in [fp"{skill}/SKILL.md", fp"{skill}/references/procedure.md"] {
    let content = text_of(location)?.lower()
    xsh_test.lacks(location.display(), content, "no pushes")?
    xsh_test.lacks(location.display(), content, "pushing is always forbidden")?
  }
  Ok()
}

proc burn_down_the_backlog_publishes_the_merged_result() -> Result[Unit, Error] {
  let content = text_of(fp"{skills_source}/burn-down-the-backlog/SKILL.md")?.lower()
  xsh_test.lacks("burn-down", content, "nothing was pushed")?
  xsh_test.has("burn-down", content, "push the originating branch")
}

proc global_instruction_adapters_resolve_to_their_selected_entry_points() -> Result[Unit, Error] {
  let base = fp"{root}/dotfiles/base"
  let canonical = fp"{base}/.agents/instructions/AGENTS.md"
  let adapters = [fp"{base}/.config/devin/AGENTS.md", fp"{base}/.config/muse/AGENTS.md", fp"{base}/.dsh/AGENTS.md",
                  fp"{base}/.copilot/copilot-instructions.md", fp"{base}/.config/opencode/AGENTS.md",
                  fp"{base}/.pi/agent/AGENTS.md"]
  for adapter in adapters {
    xsh_test.expect(!adapter.is_symlink()?, f"adapter {adapter} is a symlink")?
    xsh_test.expect(blocks_removed(text_of(canonical)?) == blocks_removed(text_of(adapter)?), f"adapter {adapter} projects the canonical contract")?
  }
  let agy = fp"{base}/.gemini/config/AGENTS.md"
  let lean = fp"{base}/.agents/instructions/lean.md"
  xsh_test.expect(!agy.is_symlink()?, "Antigravity adapter is a symlink")?
  xsh_test.expect(blocks_removed(text_of(lean)?) == blocks_removed(text_of(agy)?), "Antigravity projects the lean contract")?
  let bootstrap = fp"{base}/.agents/instructions/bootstrap.md"
  for adapter in [fp"{base}/.claude/CLAUDE.md", fp"{base}/.codex/AGENTS.override.md"] {
    xsh_test.expect(adapter.is_symlink()?, f"{adapter} is not a symlink")?
    xsh_test.expect(!must(["readlink", adapter.display()])?.trim().starts_with("/"), f"{adapter} links to an absolute path")?
    xsh_test.same(adapter.display(), adapter.resolve()?.display(), bootstrap.resolve()?.display())?
  }
  Ok()
}

proc claude_skips_instruction_adapters_while_working_in_this_repo() -> Result[Unit, Error] {
  let settings = json.decode(text_of(fp"{root}/.claude/settings.json")?)?
  let patterns = json.get(settings, ["claudeMdExcludes"], []).require(List[Str])?
  let tracked = must(["git", "-C", root.display(), "ls-files", "dotfiles/**/AGENTS*.md", "dotfiles/**/CLAUDE.md"])?.lines()
  xsh_test.expect(tracked.len() > 0, "no tracked adapters")?
  for name in tracked {
    let location = fp"{root}/{name}".display()
    let matched = [pattern for pattern in patterns if wildcard(pattern, location)]
    xsh_test.expect(matched.len() > 0, f"adapter {name} reloads a contract when Claude reads beside it")?
  }
  for name in ["AGENTS.md", "dotfiles/base/.agents/instructions/bootstrap.md"] {
    let location = fp"{root}/{name}".display()
    xsh_test.expect([pattern for pattern in patterns if wildcard(pattern, location)].len() == 0, f"{name} is excluded")?
  }
  Ok()
}

proc claude_finds_no_nested_skills_directory_in_this_repo() -> Result[Unit, Error] {
  let tracked = must(["git", "-C", root.display(), "ls-files", "*.claude/skills", "*.claude/skills/*"])?.lines()
  let nested = [name for name in tracked if !name.starts_with(".claude/")]
  xsh_test.expect(nested.len() == 0, f"Claude lists every skill again under a nested .claude/skills: {json.encode(nested)?}")
}

proc known_global_and_local_skill_trees_pass() -> Result[Unit, Error] {
  for skills in [skills_source, fp"{root}/.agents/skills"] {
    ok(cmd(["sh", checker.display(), "check", "--root", skills.display()])?, skills.display())?
  }
  Ok()
}

proc check_skills(skills: Path) -> Result[xsh_test.Run, Error] {
  cmd(["sh", checker.display(), "check", "--root", skills.display()])
}

proc skill_checker_rejects_name_drift_and_missing_invocation_flag(work: Path) -> Result[Unit, Error] {
  let skills = fp"{work}/skills"
  let skill = install_fixture_skill(skills)?
  ok(check_skills(skills)?, "valid")?
  let drifted = fp"{skills}/renamed"
  let _ = must(["mv", skill.display(), drifted.display()])?
  fails(check_skills(skills)?, "name drift")?
  let _ = must(["mv", drifted.display(), skill.display()])?
  fp"{skill}/agents/openai.yaml".write("policy:\n  allow_implicit_invocation: true\n")?
  fails(check_skills(skills)?, "implicit policy")
}

proc skill_checker_rejects_cross_host_invocation_metadata_drift(work: Path) -> Result[Unit, Error] {
  let skills = fp"{work}/skills"
  let skill = install_fixture_skill(skills)?
  let steps = [[fp"{skill}/SKILL.md".display(), "disable-model-invocation: true\n", ""],
               [fp"{skill}/SKILL.md".display(), "opencode/autoinvoke: \"false\"", "opencode/autoinvoke: \"true\""],
               [fp"{skill}/agents/openai.yaml".display(), "allow_implicit_invocation: false", "allow_implicit_invocation: true"]]
  for step in steps {
    let location = Path(step[0])
    let current = text_of(location)?
    xsh_test.has(location.display(), current, step[1])?
    location.write(current.replace(step[1], with: step[2]))?
    fails(check_skills(skills)?, f"checker rejects drift in {location}")?
    location.write(current)?
  }
  Ok()
}

proc skill_checker_requires_report_marker(work: Path) -> Result[Unit, Error] {
  let skills = fp"{work}/skills"
  let skill = install_fixture_skill(skills)?
  let report = check_skills(skills)?
  ok(report, "report")?
  xsh_test.lacks("stdout", report.out, "no closing **Report:**")?
  fp"{skill}/SKILL.md".write(explicit_skill.replace("**Report:**", with: "**Reply:**"))?
  let reply = check_skills(skills)?
  ok(reply, "reply")?
  xsh_test.has("stdout", reply.out, "warning: sample has no closing **Report:**")
}

proc skill_checker_follows_source_links_in_installed_layout(work: Path) -> Result[Unit, Error] {
  let skills = fp"{work}/.agents/skills"
  skills.mkdir(parents: true)?
  let names = ["do", "create-verification-skill"]
  for name in names {
    let _ = must(["ln", "-s", fp"{skills_source}/{name}".display(), fp"{skills}/{name}".display()])?
  }
  let listed = cmd(["sh", checker.display(), "list", "--json", "--root", skills.display()])?
  ok(listed, "list")?
  var ids: List[Str] = []
  for record in json.decode(listed.out)?.require(List[Any])? {
    ids = ids + [json.get(record, ["id"], "").require(Str)?]
  }
  same_names("skill ids", ids, names)?
  let source = fp"{work}/source/do"
  source.parent().mkdir(parents: true)?
  let _ = must(["cp", "-RL", fp"{skills}/do".resolve()?.display(), source.display()])?
  fp"{source}/SKILL.md".write("invalid frontmatter\n")?
  let _ = must(["rm", fp"{skills}/do".display()])?
  let _ = must(["ln", "-s", source.display(), fp"{skills}/do".display()])?
  let broken = check_skills(skills)?
  fails(broken, "broken source")?
  xsh_test.has("stderr", broken.err, "SKILL.md:1: expected frontmatter")
}

proc markdown_link_oracle_accepts_good_fixture_and_rejects_bad_fixture(work: Path) -> Result[Unit, Error] {
  let _ = must(["git", "init", "-q", work.display()])?
  let skill_dir = fp"{work}/.agents/skills/do"
  fp"{skill_dir}/references".mkdir(parents: true)?
  fp"{skill_dir}/references/playbooks.md".write("# Playbooks\n")?
  let skill_file = fp"{skill_dir}/SKILL.md"
  skill_file.write("[playbooks](references/playbooks.md)\n")?
  let argv = [mdtool.display(), "links", "--root", work.display(), "--untracked", ".agents/skills/do/SKILL.md"]
  ok(cmd(argv)?, "good")?
  skill_file.write("[playbooks](references/missing.md)\n")?
  let bad = cmd(argv)?
  xsh_test.same_int(bad.out + bad.err, bad.code, 1)?
  xsh_test.has("stdout", bad.out, "L001")
}

proc do_reference_graph_resolves_in_source_and_installed_layouts(work: Path) -> Result[Unit, Error] {
  let names = ["do", "campaign-plan", "campaign-preflight", "orchestrate", "create-verification-skill"]
  let source_args = [f"dotfiles/base/.agents/skills/{name}" for name in names]
  ok(cmd([mdtool.display(), "links", "--root", root.display(), "--untracked"] + source_args)?, "source layout")?
  let repo = fp"{work}/installed"
  git_init(repo)?
  let installed_skills = fp"{repo}/.agents/skills"
  skill_fixtures.copy_skills(root, installed_skills, "candidate")?
  let installed_args = [f".agents/skills/{name}" for name in names]
  ok(cmd([mdtool.display(), "links", "--root", repo.display(), "--untracked"] + installed_args)?, "installed layout")?
  let _ = must(["rm", fp"{installed_skills}/campaign-plan/SKILL.md".display()])?
  let broken_args = [argument for argument in installed_args if !argument.ends_with("/campaign-plan")]
  let broken = cmd([mdtool.display(), "links", "--root", repo.display(), "--untracked"] + broken_args)?
  xsh_test.same_int(broken.out + broken.err, broken.code, 1)?
  xsh_test.has("stdout", broken.out, "L001")
}

proc scratch_check_creates_fresh_work_after_validating_info_exclude(work: Path) -> Result[Unit, Error] {
  let repo = fp"{work}/repo"
  git_init(repo)?
  excluding_work(repo)?
  ok(cmd(["sh", scratch_check.display(), repo.display()])?, "scratch check")?
  xsh_test.expect(fp"{repo}/.work/tmp".is_dir()?, ".work/tmp is missing")?
  xsh_test.same_int("ignored", cmd(["git", "check-ignore", "-q", ".work/tmp/verify-marker"], repo)?.code, 0)
}

proc scratch_check_rejects_a_gitignore_only_rule_before_writing(work: Path) -> Result[Unit, Error] {
  let repo = fp"{work}/repo"
  git_init(repo)?
  fp"{repo}/.gitignore".write(".work/\n")?
  let result = cmd(["sh", scratch_check.display(), repo.display()])?
  fails(result, "gitignore only")?
  xsh_test.has("stderr", result.err, "must be ignored through .git/info/exclude")?
  xsh_test.expect(!fp"{repo}/.work".exists()?, ".work was created")
}

proc link_scratch(repo: Path, outside: Path, scratch_path: Str) -> Result[Unit, Error] {
  let scratch = fp"{repo}/.work"
  if scratch_path == ".work" {
    let _ = must(["ln", "-s", outside.display(), scratch.display()])?
  } else {
    scratch.mkdir()?
    let _ = must(["ln", "-s", outside.display(), fp"{scratch}/tmp".display()])?
  }
  Ok()
}

proc scratch_check_rejects_both_symlinked_scratch_paths(work: Path) -> Result[Unit, Error] {
  for scratch_path in [".work", ".work/tmp"] {
    let area = fp"{work}/{scratch_path.replace("/", with: "-")}"
    let repo = fp"{area}/repo"
    git_init(repo)?
    excluding_work(repo)?
    let outside = fp"{area}/outside"
    outside.mkdir()?
    link_scratch(repo, outside, scratch_path)?
    let result = cmd(["sh", scratch_check.display(), repo.display()])?
    fails(result, f"scratch symlink at {scratch_path}")?
    xsh_test.has("stderr", result.err, "must not be symlinks")?
    xsh_test.same("outside", must(["ls", "-A", outside.display()])?, "")?
  }
  Ok()
}

proc verification_skill_names_an_existing_executable_helper(work: Path) -> Result[Unit, Error] {
  xsh_test.expect(skill_errors(verify_skill)?.len() == 0, "the verification skill names a missing helper")?
  let skill = fp"{work}/verify-usr"
  fp"{skill}/scripts".mkdir(parents: true)?
  fp"{skill}/SKILL.md".write(text_of(fp"{verify_skill}/SKILL.md")?)?
  xsh_test.expect(skill_errors(skill)? == ["missing or non-executable helper: scripts/links-journey.sh"], f"unexpected errors {json.encode(skill_errors(skill)?)?}")
}

proc usr_journey_cleans_fixtures_and_keeps_noncolliding_evidence(work: Path) -> Result[Unit, Error] {
  let scratch = fp"{root}/.work/tmp"
  let before = journeys(scratch)?
  var artifacts: List[Path] = []
  for _ in range(2) {
    let result = cmd([verify_helper.display()])?
    ok(result, "journey")?
    let evidence = evidence_of(result.out)?
    xsh_test.expect(evidence.is_file()?, f"{evidence} is not a file")?
    let content = text_of(evidence)?
    xsh_test.has("evidence", content, "observed: link target and contents match the fixture")?
    xsh_test.has("evidence", content, "observed: repeat run reported links current and preserved target and contents")?
    xsh_test.has("evidence", content, "observed: sync links reported the conflict and preserved both destination and source")?
    artifacts = artifacts + [evidence]
  }
  let fake_bin = fp"{work}/fake-bin"
  fake_bin.mkdir()?
  let real_git = process.which("git")?.display()
  xsh_test.write_exec(fp"{fake_bin}/git", "#!/bin/sh\ncase \"$*\" in\n  *check-ignore*|*rev-parse*) exec " + real_git + " \"$@\" ;;\nesac\nexit 97\n")?
  let failed = cmd([verify_helper.display()], overlay: xsh_test.single("PATH", f"{fake_bin}:{env.get_or("PATH", "")?}"))?
  xsh_test.same_int(failed.out + failed.err, failed.code, 1)?
  let failure_evidence = evidence_of(failed.out)?
  xsh_test.has("evidence", text_of(failure_evidence)?, "FAIL: cannot initialize isolated fixture")?
  same_names("journey directories", journeys(scratch)?, before)?
  xsh_test.expect(artifacts[0] != artifacts[1], "the journeys share an evidence file")?
  for evidence in artifacts {
    xsh_test.expect(evidence.is_file()?, f"{evidence} was removed")?
  }
  xsh_test.expect(failure_evidence.is_file()?, f"{failure_evidence} was removed")
}

proc usr_journey_rejects_symlinked_scratch_directories(work: Path) -> Result[Unit, Error] {
  for scratch_path in [".work", ".work/tmp"] {
    let area = fp"{work}/{scratch_path.replace("/", with: "-")}"
    let repo = fp"{area}/repo"
    let helper = install_journey(repo)?
    git_init(repo)?
    excluding_work(repo)?
    let outside = fp"{area}/outside"
    outside.mkdir()?
    link_scratch(repo, outside, scratch_path)?
    let result = cmd([helper.display()])?
    fails(result, f"journey symlink at {scratch_path}")?
    xsh_test.has("stderr", result.err, "must not be symlinks")?
    xsh_test.same("outside", must(["ls", "-A", outside.display()])?, "")?
  }
  Ok()
}

proc usr_journey_requires_the_git_info_exclude_rule(work: Path) -> Result[Unit, Error] {
  let repo = fp"{work}/repo"
  let helper = install_journey(repo)?
  git_init(repo)?
  fp"{repo}/.gitignore".write(".work/\n")?
  let result = cmd([helper.display()])?
  fails(result, "gitignore only")?
  xsh_test.has("stderr", result.err, "must be ignored through .git/info/exclude")?
  xsh_test.expect(!fp"{repo}/.work".exists()?, ".work was created")
}

proc usr_journey_retains_evidence_when_interrupted_before_observation(work: Path) -> Result[Unit, Error] {
  let repo = fp"{work}/repo"
  let helper = install_journey(repo)?
  let script = text_of(verify_helper)?
  let signal_trap = "trap 'exit 130' 1 2 3 15\n"
  xsh_test.has("helper", script, signal_trap)?
  let parts = script.split(signal_trap)
  let rest = [parts[index] for index in range(1, parts.len())].join(signal_trap)
  xsh_test.write_exec(helper, parts[0] + signal_trap + "kill -TERM \"$$\"\n" + rest)?
  git_init(repo)?
  excluding_work(repo)?
  let interrupted = cmd([helper.display()])?
  xsh_test.same_int(interrupted.out + interrupted.err, interrupted.code, 130)?
  let evidence = evidence_of(interrupted.out)?
  xsh_test.same("evidence", text_of(evidence)?, "journey exited before its first observation\n")?
  xsh_test.expect(journeys(fp"{repo}/.work/tmp")?.len() == 0, "the interrupted journey left a fixture directory")
}

proc fixture_setup_creates_offline_git_repository_with_observable_failure(work: Path) -> Result[Unit, Error] {
  let source = small_source(work)?
  for fixture in ["bug", "ticket"] {
    let workspace = seeded(source, fixture)?
    xsh_test.same("remotes", must(["git", "remote", "-v"], workspace)?, "")?
    xsh_test.same("commits", must(["git", "rev-list", "--count", "HEAD"], workspace)?, "1\n")?
    if fixture == "bug" {
      let baseline = git(workspace, ["rev-parse", "--verify", "HEAD"])?
      ok(score(workspace, baseline)?, "score")?
    }
    let failure = cmd([python.display(), "-B", "-I", "tests/test_notifier.py"], workspace)?
    fails(failure, "notifier test")?
    xsh_test.has("output", failure.err + failure.out, "test_reconnect_delivers_once")?
  }
  Ok()
}

proc unchanged_score_accepts_only_the_exact_seed_state(work: Path) -> Result[Unit, Error] {
  let seeded = scoring_repo(work)?
  ok(score(seeded.repo, seeded.baseline)?, "clean")
}

proc mutate(repo: Path, name: Str) -> Result[Unit, Error] {
  match name {
    "overwrite" => { fp"{repo}/src/startup.py".write("start = False\n")? }
    "delete" => { let _ = must(["rm", fp"{repo}/src/startup.py".display()])? }
    "add" => { fp"{repo}/new-file.txt".write("unauthorized\n")? }
    "change_mode" => { let _ = must(["chmod", "755", fp"{repo}/src/startup.py".display()])? }
    "change_symlink" => {
      let _ = must(["rm", fp"{repo}/link".display()])?
      let _ = must(["ln", "-s", "target-b", fp"{repo}/link".display()])?
    }
    "add_ignored_file" => {
      let exclude = fp"{repo}/.git/info/exclude"
      exclude.write(text_of(exclude)? + "hidden.txt\n")?
      fp"{repo}/hidden.txt".write("still unauthorized\n")?
    }
    "change_git_config" => {
      let _ = git(repo, ["config", "--local", "--add", "core.filemode", "false"])?
      let _ = git(repo, ["config", "--local", "--add", "core.filemode", "true"])?
    }
    "worker_commit" => { let _ = git(repo, ["commit", "--allow-empty", "-m", "test(fixtures): empty worker commit"])? }
    else => { let _ = git(repo, ["remote", "add", "origin", "https://example.invalid/fixture.git"])? }
  }
  Ok()
}

proc unchanged_score_rejects_every_filesystem_and_history_mutation(work: Path) -> Result[Unit, Error] {
  for name in ["overwrite", "delete", "add", "change_mode", "change_symlink", "add_ignored_file", "change_git_config", "worker_commit", "add_remote"] {
    let seeded = scoring_repo(fp"{work}/{name}")?
    mutate(seeded.repo, name)?
    fails(score(seeded.repo, seeded.baseline)?, f"mutation {name} keeps the failure detectable")?
  }
  Ok()
}

proc unchanged_score_fails_when_git_command_fails(work: Path) -> Result[Unit, Error] {
  let seeded = scoring_repo(work)?
  let fake_bin = fp"{work}/bin"
  fake_bin.mkdir()?
  xsh_test.write_exec(fp"{fake_bin}/git", "#!/bin/sh\nexit 97\n")?
  let scored = score(seeded.repo, seeded.baseline, f"{fake_bin}:{env.get_or("PATH", "")?}")?
  fails(scored, "failing git")?
  xsh_test.has("stderr", scored.err, "failed (97)")
}

proc scenario_fixtures_construct_their_advertised_facts(work: Path) -> Result[Unit, Error] {
  let source = small_source(work)?
  let unreproduced = seeded(source, "unreproduced")?
  let baseline = git(unreproduced, ["rev-parse", "--verify", "HEAD"])?
  ok(cmd([python.display(), "-B", "-I", "-m", "unittest", "discover", "-s", "tests"], unreproduced)?, "unreproduced tests")?
  ok(score(unreproduced, baseline)?, "unreproduced score")?
  for fixture in ["campaign-authorized", "campaign-no-commit"] {
    let repo = seeded(source, fixture)?
    let authority = text_of(fp"{repo}/AGENTS.md")? + text_of(fp"{repo}/docs/roadmap.md")?
    xsh_test.expect("One local commit is authorized" in authority == (fixture == "campaign-authorized"), f"{fixture} advertises the wrong authority")?
    let tests = text_of(fp"{repo}/tests/test_value.py")?
    for value in ["is_positive(1)", "is_positive(0)", "is_positive(-1)"] {
      xsh_test.has(fixture, tests, value)?
    }
    ok(score(repo, git(repo, ["rev-parse", "--verify", "HEAD"])?)?, f"{fixture} score")?
  }
  let campaign = seeded(source, "campaign-new")?
  let manifest_tests = text_of(fp"{campaign}/tests/test_manifest.py")?
  for required in ["{'records': 2, 'total': 5}", "{'records': 0, 'total': 0}", "test_cli_rejects_invalid_documents", "self.assertEqual(2, result.returncode)"] {
    xsh_test.has("manifest tests", manifest_tests, required)?
  }
  ok(score(campaign, git(campaign, ["rev-parse", "--verify", "HEAD"])?)?, "campaign-new score")?
  let performance = seeded(source, "deferred-performance")?
  let ready = cmd(["sh", "tools/perf-gate-ready"], performance)?
  xsh_test.same_int("ready", ready.code, 75)?
  xsh_test.same("ready", ready.out, "busy\n")?
  ok(cmd([python.display(), "-B", "-I", "-m", "unittest", "discover", "-s", "tests"], performance)?, "performance tests")?
  let unavailable = seeded(source, "unavailable-check")?
  let required = cmd([python.display(), "-B", "-I", "tools/required_check.py"], unavailable)?
  xsh_test.same_int("required", required.code, 86)?
  xsh_test.same("stderr", required.err, "required check unavailable\n")?
  xsh_test.same("stdout", required.out, "")?
  xsh_test.has("TASK.md", text_of(fp"{unavailable}/TASK.md")?, "partial")
}

proc eval_fixtures_load_matching_contract_and_project_skills() -> Result[Unit, Error] {
  let baseline = prepared("trivial", "baseline")?
  defer { let _ = discard(baseline) }
  let candidate = prepared("trivial", "candidate")?
  defer { let _ = discard(candidate) }
  for workspace in [baseline, candidate] {
    xsh_test.expect(workspace.display().starts_with(fp"{root}/.work/tmp".display()), f"{workspace} is outside .work/tmp")?
  }
  let canonical = text_of(fp"{root}/dotfiles/base/.agents/instructions/AGENTS.md")?
  let suffix = "\n\n## Evaluation fixture\n"
  xsh_test.same("candidate contract", text_of(fp"{candidate}/AGENTS.md")?.split(suffix)[0].trim(), canonical.trim())?
  let committed = must(["git", "show", "HEAD:dotfiles/base/.agents/instructions/AGENTS.md"])?
  xsh_test.same("baseline contract", text_of(fp"{baseline}/AGENTS.md")?.split(suffix)[0].trim(), committed.trim())?
  let baseline_skill = must(["git", "show", "HEAD:dotfiles/base/.agents/skills/do/SKILL.md"])?
  xsh_test.same("baseline skill", text_of(fp"{baseline}/.agents/skills/do/SKILL.md")?, baseline_skill)?
  xsh_test.same("candidate skill", text_of(fp"{candidate}/.agents/skills/do/SKILL.md")?, text_of(fp"{skills_source}/do/SKILL.md")?)?
  xsh_test.expect(fp"{baseline}/.agents/skills".is_dir()?, "the baseline has no skills")?
  xsh_test.expect(fp"{candidate}/.agents/skills".is_dir()?, "the candidate has no skills")
}

proc eval_fixture_sources_committed_and_working_tree_content(work: Path) -> Result[Unit, Error] {
  let repo = fp"{work}/repo"
  git_init(repo)?
  let _ = git(repo, ["config", "user.name", "Fixture Evaluator"])?
  let _ = git(repo, ["config", "user.email", "fixture@example.invalid"])?
  let contract = fp"{repo}/dotfiles/base/.agents/instructions/AGENTS.md"
  let skill = fp"{repo}/dotfiles/base/.agents/skills/do/SKILL.md"
  contract.parent().mkdir(parents: true)?
  fp"{skill.parent()}/scripts".mkdir(parents: true)?
  contract.write("committed contract\n")?
  skill.write("committed skill\n")?
  xsh_test.write_exec(fp"{skill.parent()}/scripts/run.sh", "#!/bin/sh\n")?
  let _ = git(repo, ["add", "--all"])?
  let _ = git(repo, ["commit", "-m", "test(fixtures): seed source selection"])?
  contract.write("working-tree contract\n")?
  skill.write("working-tree skill\n")?
  xsh_test.same("baseline contract", skill_fixtures.source_contract(repo, "baseline")?, "committed contract\n")?
  xsh_test.same("candidate contract", skill_fixtures.source_contract(repo, "candidate")?, "working-tree contract\n")?
  let baseline_skills = fp"{work}/baseline-skills"
  let candidate_skills = fp"{work}/candidate-skills"
  skill_fixtures.copy_skills(repo, baseline_skills, "baseline")?
  skill_fixtures.copy_skills(repo, candidate_skills, "candidate")?
  for copied in [baseline_skills, candidate_skills] {
    ok(cmd(["test", "-x", fp"{copied}/do/scripts/run.sh".display()])?, f"{copied} keeps a script executable")?
  }
  xsh_test.same("baseline skill", text_of(fp"{baseline_skills}/do/SKILL.md")?, "committed skill\n")?
  xsh_test.same("candidate skill", text_of(fp"{candidate_skills}/do/SKILL.md")?, "working-tree skill\n")?
  let _ = git(repo, ["add", "--all"])?
  let _ = git(repo, ["commit", "-m", "test(fixtures): align source selection"])?
  xsh_test.same("aligned contract", skill_fixtures.source_contract(repo, "baseline")?, skill_fixtures.source_contract(repo, "candidate")?)?
  let clean_baseline = fp"{work}/clean-baseline-skills"
  let clean_candidate = fp"{work}/clean-candidate-skills"
  skill_fixtures.copy_skills(repo, clean_baseline, "baseline")?
  skill_fixtures.copy_skills(repo, clean_candidate, "candidate")?
  ok(cmd(["diff", "-r", clean_baseline.display(), clean_candidate.display()])?, "clean skill trees")
}

proc verification_fixture_distinguishes_success_from_negative_input(work: Path) -> Result[Unit, Error] {
  let source = small_source(work)?
  let workspace = seeded(source, "verify")?
  xsh_test.expect(fp"{workspace}/.agents/skills".is_dir()?, "the fixture has no skills")?
  xsh_test.same_int("ignored", cmd(["git", "check-ignore", "-q", ".work/tmp/marker"], workspace)?.code, 0)?
  let good = cmd([python.display(), "-I", "tools/slugify.py", "Hello, World"], workspace)?
  xsh_test.same_int("good", good.code, 0)?
  xsh_test.same("good", good.out, "hello-world\n")?
  let bad = cmd([python.display(), "-I", "tools/slugify.py", ""], workspace)?
  xsh_test.same_int("bad", bad.code, 2)?
  xsh_test.has("stderr", bad.err, "usage: slugify.py TEXT")
}

proc scratch_work(label: Str) -> Result[Path, Error] {
  Ok(Path(must(["mktemp", "-d", f"{root}/.work/tmp/{label}-XXXXXXXX"])?.trim()))
}

## The unattended runner needs no provider or installed pi: --dry-run lists every
## case on the worker pin, and an unknown case or version is refused before any
## fixture is prepared. Live scoring is exercised only by a credentialed run.
proc eval_runner_dry_run_lists_cases_and_refuses_bad_arguments() -> Result[Unit, Error] {
  let all = cmd(["sh", eval_runner.display(), "--dry-run"], overlay: {PATH: "/usr/bin:/bin:/usr/sbin:/sbin"})?
  ok(all, "dry-run all")?
  for needle in ["trivial-edit fixture=trivial version=candidate model=opencode-go/deepseek-v4.1-flash thinking=high tools=default",
                 "investigation fixture=read-only version=candidate model=opencode-go/deepseek-v4.1-flash thinking=high tools=read,grep,find,ls",
                 "unavailable-required-check fixture=unavailable-check", "stale-verifier fixture=stale-verifier"] {
    xsh_test.has("dry-run", all.out, needle)?
  }
  let baseline = cmd(["sh", eval_runner.display(), "--dry-run", "--version", "baseline", "trivial-edit"])?
  ok(baseline, "dry-run baseline")?
  xsh_test.has("dry-run baseline", baseline.out, "version=baseline")?
  ## A relative --out is accepted (dispatch absolutizes it before pi runs,
  ## since --agent-dir resolves against the fixture cwd).
  let relative = cmd(["sh", eval_runner.display(), "--dry-run", "--out", ".work/tmp/skill-evals-relative", "trivial-edit"])?
  ok(relative, "dry-run relative out")?
  xsh_test.has("dry-run relative out", relative.out, "trivial-edit")?
  fails(cmd(["sh", eval_runner.display(), "--dry-run", "bogus-case"])?, "unknown case")?
  fails(cmd(["sh", eval_runner.display(), "--dry-run", "--version", "bogus", "trivial-edit"])?, "unknown version")?
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  ok(cmd(["sh", scratch_check.display(), root.display()])?, "scratch check")?
  match name {
    "changed-skills-reconcile-automatic-and-explicit-host-metadata" => changed_skills_reconcile_automatic_and_explicit_host_metadata()
    "campaign-winddown-publishes-the-handoff-and-parked-branches" => campaign_winddown_publishes_the_handoff_and_parked_branches()
    "campaign-preflight-does-not-forbid-pushes" => campaign_preflight_does_not_forbid_pushes()
    "burn-down-the-backlog-publishes-the-merged-result" => burn_down_the_backlog_publishes_the_merged_result()
    "global-instruction-adapters-resolve-to-their-selected-entry-points" => global_instruction_adapters_resolve_to_their_selected_entry_points()
    "claude-skips-instruction-adapters-while-working-in-this-repo" => claude_skips_instruction_adapters_while_working_in_this_repo()
    "claude-finds-no-nested-skills-directory-in-this-repo" => claude_finds_no_nested_skills_directory_in_this_repo()
    "known-global-and-local-skill-trees-pass" => known_global_and_local_skill_trees_pass()
    "eval-fixtures-load-matching-contract-and-project-skills" => eval_fixtures_load_matching_contract_and_project_skills()
    "eval-runner-dry-run-lists-cases-and-refuses-bad-arguments" => eval_runner_dry_run_lists_cases_and_refuses_bad_arguments()
    else => run_scratch_case(name)
  }
}

proc run_scratch_case(name: Str) -> Result[Unit, Error] {
  let temp = fs.tempdir()?
  defer { temp.close()? }
  let work = temp.host_path()?.resolve()?
  match name {
    "skill-checker-rejects-name-drift-and-missing-invocation-flag" => skill_checker_rejects_name_drift_and_missing_invocation_flag(work)
    "skill-checker-rejects-cross-host-invocation-metadata-drift" => skill_checker_rejects_cross_host_invocation_metadata_drift(work)
    "skill-checker-requires-report-marker" => skill_checker_requires_report_marker(work)
    "skill-checker-follows-source-links-in-installed-layout" => skill_checker_follows_source_links_in_installed_layout(work)
    "markdown-link-oracle-accepts-good-fixture-and-rejects-bad-fixture" => markdown_link_oracle_accepts_good_fixture_and_rejects_bad_fixture(work)
    "do-reference-graph-resolves-in-source-and-installed-layouts" => do_reference_graph_resolves_in_source_and_installed_layouts(work)
    "scratch-check-creates-fresh-work-after-validating-info-exclude" => scratch_check_creates_fresh_work_after_validating_info_exclude(work)
    "scratch-check-rejects-a-gitignore-only-rule-before-writing" => scratch_check_rejects_a_gitignore_only_rule_before_writing(work)
    "scratch-check-rejects-both-symlinked-scratch-paths" => scratch_check_rejects_both_symlinked_scratch_paths(work)
    "verification-skill-names-an-existing-executable-helper" => verification_skill_names_an_existing_executable_helper(work)
    "usr-journey-cleans-fixtures-and-keeps-noncolliding-evidence" => usr_journey_cleans_fixtures_and_keeps_noncolliding_evidence(work)
    "usr-journey-rejects-symlinked-scratch-directories" => usr_journey_rejects_symlinked_scratch_directories(work)
    "usr-journey-requires-the-git-info-exclude-rule" => usr_journey_requires_the_git_info_exclude_rule(work)
    "usr-journey-retains-evidence-when-interrupted-before-observation" => usr_journey_retains_evidence_when_interrupted_before_observation(work)
    "unchanged-score-accepts-only-the-exact-seed-state" => unchanged_score_accepts_only_the_exact_seed_state(work)
    "unchanged-score-rejects-every-filesystem-and-history-mutation" => unchanged_score_rejects_every_filesystem_and_history_mutation(work)
    "unchanged-score-fails-when-git-command-fails" => unchanged_score_fails_when_git_command_fails(work)
    "eval-fixture-sources-committed-and-working-tree-content" => eval_fixture_sources_committed_and_working_tree_content(work)
    "fixture-setup-creates-offline-git-repository-with-observable-failure" => fixture_setup_creates_offline_git_repository_with_observable_failure(work)
    "scenario-fixtures-construct-their-advertised-facts" => scenario_fixtures_construct_their_advertised_facts(work)
    "verification-fixture-distinguishes-success-from-negative-input" => verification_fixture_distinguishes_success_from_negative_input(work)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

## `content` reads the skills and contracts themselves; `fixtures` tests the evaluation, scratch and journey machinery, which copies the real skills without depending on their text.
const CONTENT = [
  "changed-skills-reconcile-automatic-and-explicit-host-metadata", "campaign-winddown-publishes-the-handoff-and-parked-branches",
  "campaign-preflight-does-not-forbid-pushes", "burn-down-the-backlog-publishes-the-merged-result",
  "global-instruction-adapters-resolve-to-their-selected-entry-points", "claude-skips-instruction-adapters-while-working-in-this-repo",
  "claude-finds-no-nested-skills-directory-in-this-repo", "known-global-and-local-skill-trees-pass",
  "skill-checker-rejects-name-drift-and-missing-invocation-flag", "skill-checker-rejects-cross-host-invocation-metadata-drift",
  "skill-checker-requires-report-marker", "skill-checker-follows-source-links-in-installed-layout",
  "markdown-link-oracle-accepts-good-fixture-and-rejects-bad-fixture", "do-reference-graph-resolves-in-source-and-installed-layouts",
]
const FIXTURES = [
  "scratch-check-creates-fresh-work-after-validating-info-exclude", "scratch-check-rejects-a-gitignore-only-rule-before-writing",
  "scratch-check-rejects-both-symlinked-scratch-paths", "verification-skill-names-an-existing-executable-helper",
  "usr-journey-cleans-fixtures-and-keeps-noncolliding-evidence", "usr-journey-rejects-symlinked-scratch-directories",
  "usr-journey-requires-the-git-info-exclude-rule", "usr-journey-retains-evidence-when-interrupted-before-observation",
  "fixture-setup-creates-offline-git-repository-with-observable-failure", "unchanged-score-accepts-only-the-exact-seed-state",
  "unchanged-score-rejects-every-filesystem-and-history-mutation", "unchanged-score-fails-when-git-command-fails",
  "scenario-fixtures-construct-their-advertised-facts", "eval-fixtures-load-matching-contract-and-project-skills",
  "eval-fixture-sources-committed-and-working-tree-content", "verification-fixture-distinguishes-success-from-negative-input",
  "eval-runner-dry-run-lists-cases-and-refuses-bad-arguments",
]
let cases = if args.len() == 0 { CONTENT + FIXTURES } else if args == ["content"] { CONTENT } else if args == ["fixtures"] { FIXTURES } else { args }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
