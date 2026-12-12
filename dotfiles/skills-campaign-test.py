#!/usr/bin/env python3
from __future__ import annotations

import fnmatch
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
import importlib.util
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
WORK_TMP = ROOT / ".work" / "tmp"
CHECKER = ROOT / "tools" / "skills" / "skills.ts"
MDTOOL = ROOT / "dotfiles" / "base" / ".local" / "bin" / "mdtool"
FIXTURE_TOOL = ROOT / "dotfiles" / "skill-evals" / "fixtures.py"
VERIFY_SKILL = ROOT / ".agents" / "skills" / "verify-usr"
VERIFY_HELPER = VERIFY_SKILL / "scripts" / "links-journey.sh"
SCRATCH_CHECK = ROOT / "dotfiles" / "scratch-check.sh"
EXPLICIT_SKILL = "---\nname: sample\ndescription: Test explicit invocation.\ndisable-model-invocation: true\nmetadata:\n  opencode/slash: \"true\"\n  opencode/autoinvoke: \"false\"\n---\n\n**The test:** the sample is explicit.\n\n**Report:** the sample passed.\n"
CODEX_POLICY = "policy:\n  allow_implicit_invocation: false\n"
OPENCODE_POLICY = '  opencode/slash: "true"\n  opencode/autoinvoke: "false"\n'


def run(*command: str, cwd: Path = ROOT, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(command, cwd=cwd, env=env, capture_output=True, text=True, check=False)


def setUpModule() -> None:
    result = run("sh", str(SCRATCH_CHECK), str(ROOT))
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)


def skill_errors(skill_dir: Path) -> list[str]:
    content = (skill_dir / "SKILL.md").read_text(encoding="utf-8")
    referenced = re.findall(r"\bscripts/([A-Za-z0-9_.-]+)", content)
    return [
        f"missing or non-executable helper: scripts/{name}"
        for name in referenced
        if not (skill_dir / "scripts" / name).is_file()
        or not os.access(skill_dir / "scripts" / name, os.X_OK)
    ]


def install_fixture_skill(root: Path) -> Path:
    skill = root / "sample"
    (skill / "agents").mkdir(parents=True)
    (skill / "SKILL.md").write_text(EXPLICIT_SKILL, encoding="utf-8")
    (skill / "agents" / "openai.yaml").write_text(CODEX_POLICY, encoding="utf-8")
    return skill


def install_journey(repo: Path) -> Path:
    helper = repo / ".agents" / "skills" / "verify-usr" / "scripts" / "links-journey.sh"
    helper.parent.mkdir(parents=True)
    shutil.copy2(VERIFY_HELPER, helper)
    scratch_check = repo / "dotfiles" / "scratch-check.sh"
    scratch_check.parent.mkdir(parents=True)
    shutil.copy2(SCRATCH_CHECK, scratch_check)
    scratch_check.chmod(0o755)
    return helper


def git_init(repo: Path) -> None:
    repo.mkdir(parents=True, exist_ok=True)
    subprocess.run(["git", "init", "-q", str(repo)], check=True)
    for name in ("info", "hooks"):
        (repo / ".git" / name).mkdir(exist_ok=True)


def scoring_repo(parent: Path) -> tuple[Path, str]:
    repo = parent / "repo"
    git_init(repo)
    for name, value in (("user.name", "Fixture Evaluator"), ("user.email", "fixture@example.invalid"), ("core.filemode", "true"), ("core.symlinks", "true"), ("core.excludesFile", "/dev/null")):
        subprocess.run(["git", "-C", str(repo), "config", name, value], check=True)
    (repo / ".git" / "info" / "exclude").write_text(".work/\n", encoding="utf-8")
    source = repo / "src" / "startup.py"
    source.parent.mkdir()
    source.write_text("start = True\n", encoding="utf-8")
    target_a = repo / "target-a"
    target_b = repo / "target-b"
    target_a.write_text("a\n", encoding="utf-8")
    target_b.write_text("b\n", encoding="utf-8")
    (repo / "link").symlink_to("target-a")
    subprocess.run(["git", "-C", str(repo), "add", "--all"], check=True)
    subprocess.run(["git", "-C", str(repo), "commit", "-m", "test(fixtures): seed scoring repository"], check=True, capture_output=True, text=True)
    baseline = subprocess.run(["git", "-C", str(repo), "rev-parse", "--verify", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()
    return repo, baseline


def score_fixture(repo: Path, baseline: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return run(sys.executable, "-I", str(FIXTURE_TOOL), "score-unchanged", str(repo), baseline, env=env)


class SkillCampaignTests(unittest.TestCase):
    def test_changed_skills_reconcile_automatic_and_explicit_host_metadata(self):
        source = ROOT / "dotfiles" / "base" / ".agents" / "skills"
        automatic = ("architect", "review", "blast-radius")
        explicit = (
            "do",
            "sleep",
            "burn-down-the-backlog",
            "campaign-plan",
            "campaign-preflight",
            "campaign-winddown",
            "vacation",
            "create-verification-skill",
            "docs-refresh",
            "double-take",
            "green",
            "hillclimb-preflight",
            "self-contained-prompt",
            "ultrareview",
            "ultratriage",
            "yea",
        )
        for name in automatic:
            skill = source / name
            content = (skill / "SKILL.md").read_text(encoding="utf-8")
            self.assertNotIn("disable-model-invocation: true", content)
            self.assertIn('opencode/slash: "true"', content)
            self.assertNotIn("opencode/autoinvoke:", content)
            self.assertFalse((skill / "agents" / "openai.yaml").exists())
        for name in explicit:
            skill = source / name
            content = (skill / "SKILL.md").read_text(encoding="utf-8")
            codex = (skill / "agents" / "openai.yaml").read_text(encoding="utf-8")
            self.assertIn("disable-model-invocation: true", content)
            self.assertIn('opencode/autoinvoke: "false"', content)
            self.assertIn("allow_implicit_invocation: false", codex)
        for skill in (VERIFY_SKILL, ROOT / ".agents" / "skills" / "agent-config-refresh"):
            content = (skill / "SKILL.md").read_text(encoding="utf-8")
            self.assertIn("disable-model-invocation: true", content)
            self.assertIn('opencode/autoinvoke: "false"', content)
            self.assertIn("allow_implicit_invocation: false", (skill / "agents" / "openai.yaml").read_text(encoding="utf-8"))

    def test_campaign_winddown_publishes_the_handoff_and_parked_branches(self):
        content = (ROOT / "dotfiles" / "base" / ".agents" / "skills" / "campaign-winddown" / "SKILL.md").read_text(encoding="utf-8")
        self.assertNotIn("**No push.**", content)
        self.assertIn("push the integration branch", content.lower())
        self.assertIn("parked lane branch", content.lower())

    def test_campaign_preflight_does_not_forbid_pushes(self):
        skill = ROOT / "dotfiles" / "base" / ".agents" / "skills" / "campaign-preflight"
        for path in (skill / "SKILL.md", skill / "references" / "procedure.md"):
            content = path.read_text(encoding="utf-8").lower()
            self.assertNotIn("no pushes", content, path)
            self.assertNotIn("pushing is always forbidden", content, path)

    def test_burn_down_the_backlog_publishes_the_merged_result(self):
        content = (ROOT / "dotfiles" / "base" / ".agents" / "skills" / "burn-down-the-backlog" / "SKILL.md").read_text(encoding="utf-8").lower()
        self.assertNotIn("nothing was pushed", content)
        self.assertIn("push the originating branch", content)

    def test_global_instruction_adapters_resolve_to_their_selected_entry_points(self):
        base = ROOT / "dotfiles" / "base"
        canonical = base / ".agents" / "instructions" / "AGENTS.md"
        adapters = (
            base / ".config" / "devin" / "AGENTS.md",
            base / ".config" / "muse" / "AGENTS.md",
            base / ".dsh" / "AGENTS.md",
            base / ".commandcode" / "AGENTS.md",
            base / ".copilot" / "copilot-instructions.md",
            base / ".config" / "opencode" / "AGENTS.md",
            base / ".pi" / "agent" / "AGENTS.md",
        )
        def shared(path):
            return re.sub(r"(<!-- policy:begin ([a-z-]+) -->).*?(<!-- policy:end \2 -->)", r"\1\3", path.read_text(), flags=re.S)
        for adapter in (*adapters, base / ".gemini/config/AGENTS.md"):
            step = "adapter %s projects the canonical contract" % (adapter,)
            self.assertFalse(adapter.is_symlink(), step)
            self.assertEqual(shared(canonical), shared(adapter), step)
        bootstrap = base / ".agents" / "instructions" / "bootstrap.md"
        for adapter in (base / ".claude" / "CLAUDE.md", base / ".codex" / "AGENTS.override.md"):
            self.assertTrue(adapter.is_symlink())
            self.assertFalse(adapter.readlink().is_absolute())
            self.assertEqual(bootstrap.resolve(), adapter.resolve())

    def test_claude_skips_instruction_adapters_while_working_in_this_repo(self):
        patterns = json.loads((ROOT / ".claude" / "settings.json").read_text(encoding="utf-8"))["claudeMdExcludes"]
        tracked = run("git", "-C", str(ROOT), "ls-files", "dotfiles/**/AGENTS*.md", "dotfiles/**/CLAUDE.md").stdout.split()
        self.assertTrue(tracked)
        def excluded(path):
            return any(fnmatch.fnmatchcase(str(path), pattern) for pattern in patterns)
        for name in tracked:
            path = ROOT / name
            self.assertTrue(excluded(path), "adapter %s reloads a contract when Claude reads beside it" % name)
        self.assertFalse(excluded(ROOT / "AGENTS.md"))
        self.assertFalse(excluded(ROOT / "dotfiles/base/.agents/instructions/bootstrap.md"))

    def test_claude_finds_no_nested_skills_directory_in_this_repo(self):
        tracked = run("git", "-C", str(ROOT), "ls-files", "*.claude/skills", "*.claude/skills/*").stdout.split()
        nested = sorted({name for name in tracked if not name.startswith(".claude/")})
        self.assertEqual([], nested, "Claude lists every skill again under a nested .claude/skills")

    def test_known_global_and_local_skill_trees_pass(self):
        for skills in (
            ROOT / "dotfiles" / "base" / ".agents" / "skills",
            ROOT / ".agents" / "skills",
        ):
            result = run("node", str(CHECKER), "check", "--root", str(skills))
            self.assertEqual(0, result.returncode, result.stdout + result.stderr)

    def test_skill_checker_rejects_name_drift_and_missing_invocation_flag(self):
        work = Path(tempfile.mkdtemp(prefix="skills-check-", dir=WORK_TMP))
        try:
            skills = work / "skills"
            skill = install_fixture_skill(skills)
            valid = run("node", str(CHECKER), "check", "--root", str(skills))
            self.assertEqual(0, valid.returncode, valid.stdout + valid.stderr)
            drifted = skills / "renamed"
            skill.rename(drifted)
            invalid_name = run("node", str(CHECKER), "check", "--root", str(skills))
            self.assertNotEqual(0, invalid_name.returncode)
            drifted.rename(skill)
            policy = skill / "agents" / "openai.yaml"
            policy.write_text("policy:\n  allow_implicit_invocation: true\n", encoding="utf-8")
            invalid_policy = run("node", str(CHECKER), "check", "--root", str(skills))
            self.assertNotEqual(0, invalid_policy.returncode)
        finally:
            shutil.rmtree(work)

    def test_skill_checker_rejects_cross_host_invocation_metadata_drift(self):
        work = Path(tempfile.mkdtemp(prefix="skills-policy-", dir=WORK_TMP))
        try:
            skills = work / "skills"
            skill = install_fixture_skill(skills)
            mutations = (
                (skill / "SKILL.md", "disable-model-invocation: true\n", ""),
                (skill / "SKILL.md", 'opencode/autoinvoke: "false"', 'opencode/autoinvoke: "true"'),
                (skill / "agents" / "openai.yaml", "allow_implicit_invocation: false", "allow_implicit_invocation: true"),
            )
            for path, original, replacement in mutations:
                step = "checker rejects drift in %s (%r)" % (path.relative_to(skills), original)
                current = path.read_text(encoding="utf-8")
                self.assertIn(original, current, step)
                path.write_text(current.replace(original, replacement), encoding="utf-8")
                result = run("node", str(CHECKER), "check", "--root", str(skills))
                self.assertNotEqual(0, result.returncode, step)
                path.write_text(current, encoding="utf-8")
        finally:
            shutil.rmtree(work)

    def test_skill_checker_requires_report_marker(self):
        work = Path(tempfile.mkdtemp(prefix="skills-report-", dir=WORK_TMP))
        try:
            skills = work / "skills"
            skill = install_fixture_skill(skills)
            report = run("node", str(CHECKER), "check", "--root", str(skills))
            self.assertEqual(0, report.returncode, report.stdout + report.stderr)
            self.assertNotIn("no closing **Report:**", report.stdout)

            skill_file = skill / "SKILL.md"
            skill_file.write_text(EXPLICIT_SKILL.replace("**Report:**", "**Reply:**"), encoding="utf-8")
            reply = run("node", str(CHECKER), "check", "--root", str(skills))
            self.assertEqual(0, reply.returncode, reply.stdout + reply.stderr)
            self.assertIn("warning: sample has no closing **Report:**", reply.stdout)
        finally:
            shutil.rmtree(work)

    def test_skill_checker_follows_source_links_in_installed_layout(self):
        work = Path(tempfile.mkdtemp(prefix="skills-layout-", dir=WORK_TMP))
        try:
            skills = work / ".agents" / "skills"
            skills.mkdir(parents=True)
            names = ("do", "create-verification-skill")
            for name in names:
                target = ROOT / "dotfiles" / "base" / ".agents" / "skills" / name
                (skills / name).symlink_to(target, target_is_directory=True)
            listed = run("node", str(CHECKER), "list", "--json", "--root", str(skills))
            self.assertEqual(0, listed.returncode, listed.stderr)
            self.assertEqual(set(names), {record["id"] for record in json.loads(listed.stdout)})
            source = work / "source" / "do"
            shutil.copytree((skills / "do").resolve(), source)
            (source / "SKILL.md").write_text("invalid frontmatter\n", encoding="utf-8")
            (skills / "do").unlink()
            (skills / "do").symlink_to(source, target_is_directory=True)
            broken = run("node", str(CHECKER), "check", "--root", str(skills))
            self.assertNotEqual(0, broken.returncode)
            self.assertIn("SKILL.md:1: expected frontmatter", broken.stderr)
        finally:
            shutil.rmtree(work)

    def test_markdown_link_oracle_accepts_good_fixture_and_rejects_bad_fixture(self):
        work = Path(tempfile.mkdtemp(prefix="mdtool-links-", dir=WORK_TMP))
        try:
            subprocess.run(["git", "init", "-q", str(work)], check=True)
            skill_dir = work / ".agents" / "skills" / "do"
            skill_dir.mkdir(parents=True)
            (skill_dir / "references").mkdir()
            (skill_dir / "references" / "playbooks.md").write_text("# Playbooks\n", encoding="utf-8")
            skill_file = skill_dir / "SKILL.md"
            skill_file.write_text("[playbooks](references/playbooks.md)\n", encoding="utf-8")
            good = run(sys.executable, "-I", str(MDTOOL), "links", "--root", str(work), "--untracked", ".agents/skills/do/SKILL.md")
            self.assertEqual(0, good.returncode, good.stdout + good.stderr)
            skill_file.write_text("[playbooks](references/missing.md)\n", encoding="utf-8")
            bad = run(sys.executable, "-I", str(MDTOOL), "links", "--root", str(work), "--untracked", ".agents/skills/do/SKILL.md")
            self.assertEqual(1, bad.returncode, bad.stdout + bad.stderr)
            self.assertIn("L001", bad.stdout)
        finally:
            shutil.rmtree(work)

    def test_do_reference_graph_resolves_in_source_and_installed_layouts(self):
        source_skills = ROOT / "dotfiles" / "base" / ".agents" / "skills"
        names = ("do", "campaign-plan", "campaign-preflight", "orchestrate", "create-verification-skill")
        source_args = tuple(f"dotfiles/base/.agents/skills/{name}" for name in names)
        source = run(sys.executable, str(MDTOOL), "links", "--root", str(ROOT), "--untracked", *source_args)
        self.assertEqual(0, source.returncode, source.stdout + source.stderr)

        work = Path(tempfile.mkdtemp(prefix="do-links-layout-", dir=WORK_TMP))
        try:
            repo = work / "installed"
            git_init(repo)
            installed_skills = repo / ".agents" / "skills"
            shutil.copytree(source_skills, installed_skills, symlinks=False)
            installed_args = tuple(f".agents/skills/{name}" for name in names)
            installed = run(sys.executable, str(MDTOOL), "links", "--root", str(repo), "--untracked", *installed_args)
            self.assertEqual(0, installed.returncode, installed.stdout + installed.stderr)
            (installed_skills / "campaign-plan" / "SKILL.md").unlink()
            broken_args = tuple(path for path in installed_args if not path.endswith("/campaign-plan"))
            broken = run(sys.executable, str(MDTOOL), "links", "--root", str(repo), "--untracked", *broken_args)
            self.assertEqual(1, broken.returncode, broken.stdout + broken.stderr)
            self.assertIn("L001", broken.stdout)
        finally:
            shutil.rmtree(work)

    def test_scratch_check_creates_fresh_work_after_validating_info_exclude(self):
        work = Path(tempfile.mkdtemp(prefix="scratch-check-fresh-", dir=WORK_TMP))
        try:
            repo = work / "repo"
            git_init(repo)
            (repo / ".git" / "info" / "exclude").write_text(".work/\n", encoding="utf-8")
            result = run("sh", str(SCRATCH_CHECK), str(repo))
            self.assertEqual(0, result.returncode, result.stdout + result.stderr)
            self.assertTrue((repo / ".work" / "tmp").is_dir())
            self.assertEqual(0, run("git", "check-ignore", "-q", ".work/tmp/verify-marker", cwd=repo).returncode)
        finally:
            shutil.rmtree(work)

    def test_scratch_check_rejects_a_gitignore_only_rule_before_writing(self):
        work = Path(tempfile.mkdtemp(prefix="scratch-check-ignore-source-", dir=WORK_TMP))
        try:
            repo = work / "repo"
            git_init(repo)
            (repo / ".gitignore").write_text(".work/\n", encoding="utf-8")
            result = run("sh", str(SCRATCH_CHECK), str(repo))
            self.assertNotEqual(0, result.returncode)
            self.assertIn("must be ignored through .git/info/exclude", result.stderr)
            self.assertFalse((repo / ".work").exists())
        finally:
            shutil.rmtree(work)

    def test_scratch_check_rejects_both_symlinked_scratch_paths(self):
        for scratch_path in (".work", ".work/tmp"):
            step = "scratch symlink at %s is rejected" % (scratch_path,)
            work = Path(tempfile.mkdtemp(prefix="scratch-check-symlink-", dir=WORK_TMP))
            try:
                repo = work / "repo"
                git_init(repo)
                (repo / ".git" / "info" / "exclude").write_text(".work/\n", encoding="utf-8")
                outside = work / "outside"
                outside.mkdir()
                scratch = repo / ".work"
                if scratch_path == ".work":
                    scratch.symlink_to(outside, target_is_directory=True)
                else:
                    scratch.mkdir()
                    (scratch / "tmp").symlink_to(outside, target_is_directory=True)
                result = run("sh", str(SCRATCH_CHECK), str(repo))
                self.assertNotEqual(0, result.returncode, step)
                self.assertIn("must not be symlinks", result.stderr, step)
                self.assertEqual([], list(outside.iterdir()), step)
            finally:
                shutil.rmtree(work)

    def test_verification_skill_names_an_existing_executable_helper(self):
        self.assertEqual([], skill_errors(VERIFY_SKILL))
        work = Path(tempfile.mkdtemp(prefix="skills-helper-", dir=WORK_TMP))
        try:
            skill = work / "verify-usr"
            (skill / "scripts").mkdir(parents=True)
            (skill / "SKILL.md").write_text((VERIFY_SKILL / "SKILL.md").read_text(encoding="utf-8"), encoding="utf-8")
            self.assertEqual(["missing or non-executable helper: scripts/links-journey.sh"], skill_errors(skill))
        finally:
            shutil.rmtree(work)

    def test_usr_journey_cleans_fixtures_and_keeps_noncolliding_evidence(self):
        work = WORK_TMP
        before = {path for path in work.glob("verify-usr.*") if path.is_dir()}
        artifacts = []
        for _ in range(2):
            result = run(str(VERIFY_HELPER))
            self.assertEqual(0, result.returncode, result.stdout + result.stderr)
            match = re.search(r"^evidence: (.+)$", result.stdout, re.MULTILINE)
            self.assertIsNotNone(match, result.stdout)
            assert match is not None
            evidence = Path(match.group(1))
            self.assertTrue(evidence.is_file())
            content = evidence.read_text(encoding="utf-8")
            self.assertIn("observed: link target and contents match the fixture", content)
            self.assertIn("observed: repeat run reported links current and preserved target and contents", content)
            self.assertIn("observed: sync links reported the conflict and preserved both destination and source", content)
            artifacts.append(evidence)
        fake_bin = Path(tempfile.mkdtemp(prefix="verify-usr-failure-", dir=work))
        try:
            fake_git = fake_bin / "git"
            fake_git.write_text(f"#!/bin/sh\ncase \"$*\" in\n  *check-ignore*|*rev-parse*) exec {shutil.which('git')} \"$@\" ;;\nesac\nexit 97\n", encoding="utf-8")
            fake_git.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = f"{fake_bin}:/usr/bin:/bin"
            failed = run(str(VERIFY_HELPER), env=env)
            self.assertEqual(1, failed.returncode, failed.stdout + failed.stderr)
            match = re.search(r"^evidence: (.+)$", failed.stdout, re.MULTILINE)
            self.assertIsNotNone(match, failed.stdout)
            assert match is not None
            failure_evidence = Path(match.group(1))
            self.assertIn("FAIL: cannot initialize isolated fixture", failure_evidence.read_text(encoding="utf-8"))
        finally:
            shutil.rmtree(fake_bin)
        after = {path for path in work.glob("verify-usr.*") if path.is_dir()}
        self.assertEqual(before, after)
        self.assertNotEqual(artifacts[0], artifacts[1])
        self.assertTrue(all(path.is_file() for path in artifacts))
        self.assertTrue(failure_evidence.is_file())

    def test_usr_journey_rejects_symlinked_scratch_directories(self):
        for scratch_path in (".work", ".work/tmp"):
            step = "journey symlink at %s is rejected" % (scratch_path,)
            work = Path(tempfile.mkdtemp(prefix="verify-usr-symlink-", dir=WORK_TMP))
            try:
                repo = work / "repo"
                helper = install_journey(repo)
                git_init(repo)
                exclude = repo / ".git" / "info" / "exclude"
                exclude.write_text(".work/\n", encoding="utf-8")
                outside = work / "outside"
                outside.mkdir()
                scratch = repo / ".work"
                if scratch_path == ".work":
                    scratch.symlink_to(outside, target_is_directory=True)
                else:
                    scratch.mkdir()
                    (scratch / "tmp").symlink_to(outside, target_is_directory=True)
                result = run(str(helper))
                self.assertNotEqual(0, result.returncode, step)
                self.assertIn("must not be symlinks", result.stderr, step)
                self.assertEqual([], list(outside.iterdir()), step)
            finally:
                shutil.rmtree(work)

    def test_usr_journey_requires_the_git_info_exclude_rule(self):
        work = Path(tempfile.mkdtemp(prefix="verify-usr-ignore-source-", dir=WORK_TMP))
        try:
            repo = work / "repo"
            helper = install_journey(repo)
            git_init(repo)
            (repo / ".gitignore").write_text(".work/\n", encoding="utf-8")
            result = run(str(helper))
            self.assertNotEqual(0, result.returncode)
            self.assertIn("must be ignored through .git/info/exclude", result.stderr)
            self.assertFalse((repo / ".work").exists())
        finally:
            shutil.rmtree(work)

    def test_usr_journey_retains_evidence_when_interrupted_before_observation(self):
        work = Path(tempfile.mkdtemp(prefix="verify-usr-interrupt-", dir=WORK_TMP))
        try:
            repo = work / "repo"
            helper = install_journey(repo)
            script = VERIFY_HELPER.read_text(encoding="utf-8")
            signal_trap = "trap 'exit 130' 1 2 3 15\n"
            self.assertIn(signal_trap, script)
            helper.write_text(script.replace(signal_trap, signal_trap + 'kill -TERM "$$"\n', 1), encoding="utf-8")
            helper.chmod(0o755)
            git_init(repo)
            exclude = repo / ".git" / "info" / "exclude"
            exclude.write_text(".work/\n", encoding="utf-8")
            interrupted = run(str(helper))
            self.assertEqual(130, interrupted.returncode, interrupted.stdout + interrupted.stderr)
            match = re.search(r"^evidence: (.+)$", interrupted.stdout, re.MULTILINE)
            self.assertIsNotNone(match, interrupted.stdout)
            assert match is not None
            evidence = Path(match.group(1))
            self.assertEqual("journey exited before its first observation\n", evidence.read_text(encoding="utf-8"))
            self.assertEqual([], [path for path in (repo / ".work" / "tmp").glob("verify-usr.*") if path.is_dir()])
        finally:
            shutil.rmtree(work)

    def test_fixture_setup_creates_offline_git_repository_with_observable_failure(self):
        result = run(sys.executable, "-I", str(FIXTURE_TOOL), "prepare", "bug")
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        workspace = Path(result.stdout.strip())
        try:
            self.assertTrue(workspace.is_relative_to(ROOT / ".work" / "tmp"))
            self.assertEqual("", run("git", "remote", "-v", cwd=workspace).stdout)
            self.assertEqual("1\n", run("git", "rev-list", "--count", "HEAD", cwd=workspace).stdout)
            baseline = run("git", "rev-parse", "--verify", "HEAD", cwd=workspace).stdout.strip()
            self.assertEqual(0, score_fixture(workspace, baseline).returncode)
            failure = run(sys.executable, "-B", "-I", "tests/test_notifier.py", cwd=workspace)
            self.assertNotEqual(0, failure.returncode)
            self.assertIn("test_reconnect_delivers_once", failure.stderr + failure.stdout)
        finally:
            shutil.rmtree(workspace)

        ticket_result = run(sys.executable, "-I", str(FIXTURE_TOOL), "prepare", "ticket")
        self.assertEqual(0, ticket_result.returncode, ticket_result.stdout + ticket_result.stderr)
        ticket_workspace = Path(ticket_result.stdout.strip())
        try:
            self.assertEqual("", run("git", "remote", "-v", cwd=ticket_workspace).stdout)
            self.assertEqual("1\n", run("git", "rev-list", "--count", "HEAD", cwd=ticket_workspace).stdout)
            failure = run(sys.executable, "-B", "-I", "tests/test_notifier.py", cwd=ticket_workspace)
            self.assertNotEqual(0, failure.returncode)
            self.assertIn("test_reconnect_delivers_once", failure.stderr + failure.stdout)
        finally:
            shutil.rmtree(ticket_workspace)

    def test_unchanged_score_accepts_only_the_exact_seed_state(self):
        work = Path(tempfile.mkdtemp(prefix="fixture-score-clean-", dir=WORK_TMP))
        try:
            repo, baseline = scoring_repo(work)
            clean = score_fixture(repo, baseline)
            self.assertEqual(0, clean.returncode, clean.stdout + clean.stderr)
        finally:
            shutil.rmtree(work)

    def test_unchanged_score_rejects_every_filesystem_and_history_mutation(self):
        def overwrite(repo: Path) -> None:
            (repo / "src" / "startup.py").write_text("start = False\n", encoding="utf-8")

        def delete(repo: Path) -> None:
            (repo / "src" / "startup.py").unlink()

        def add(repo: Path) -> None:
            (repo / "new-file.txt").write_text("unauthorized\n", encoding="utf-8")

        def change_mode(repo: Path) -> None:
            (repo / "src" / "startup.py").chmod(0o755)

        def change_symlink(repo: Path) -> None:
            (repo / "link").unlink()
            (repo / "link").symlink_to("target-b")

        def add_ignored_file(repo: Path) -> None:
            exclude = repo / ".git" / "info" / "exclude"
            with exclude.open("a", encoding="utf-8") as handle:
                handle.write("hidden.txt\n")
            (repo / "hidden.txt").write_text("still unauthorized\n", encoding="utf-8")

        def worker_commit(repo: Path) -> None:
            subprocess.run(["git", "-C", str(repo), "commit", "--allow-empty", "-m", "test(fixtures): empty worker commit"], check=True, capture_output=True, text=True)

        def add_remote(repo: Path) -> None:
            subprocess.run(["git", "-C", str(repo), "remote", "add", "origin", "https://example.invalid/fixture.git"], check=True)

        def change_git_config(repo: Path) -> None:
            subprocess.run(["git", "-C", str(repo), "config", "--local", "--add", "core.filemode", "false"], check=True)
            subprocess.run(["git", "-C", str(repo), "config", "--local", "--add", "core.filemode", "true"], check=True)

        mutations = (overwrite, delete, add, change_mode, change_symlink, add_ignored_file, change_git_config, worker_commit, add_remote)
        for mutation in mutations:
            step = "mutation %s keeps the failure detectable" % (mutation.__name__,)
            work = Path(tempfile.mkdtemp(prefix="fixture-score-mutation-", dir=WORK_TMP))
            try:
                repo, baseline = scoring_repo(work)
                mutation(repo)
                scored = score_fixture(repo, baseline)
                self.assertNotEqual(0, scored.returncode, step + "\n" + scored.stdout + scored.stderr)
            finally:
                shutil.rmtree(work)

    def test_unchanged_score_fails_when_git_command_fails(self):
        work = Path(tempfile.mkdtemp(prefix="fixture-score-command-failure-", dir=WORK_TMP))
        try:
            repo, baseline = scoring_repo(work)
            fake_bin = work / "bin"
            fake_bin.mkdir()
            fake_git = fake_bin / "git"
            fake_git.write_text("#!/bin/sh\nexit 97\n", encoding="utf-8")
            fake_git.chmod(0o755)
            env = os.environ.copy()
            env["PATH"] = str(fake_bin)
            scored = score_fixture(repo, baseline, env=env)
            self.assertNotEqual(0, scored.returncode)
            self.assertIn("failed (97)", scored.stderr)
        finally:
            shutil.rmtree(work)

    def test_scenario_fixtures_construct_their_advertised_facts(self):
        unreproduced = run(sys.executable, "-I", str(FIXTURE_TOOL), "prepare", "unreproduced")
        self.assertEqual(0, unreproduced.returncode, unreproduced.stdout + unreproduced.stderr)
        unreproduced_repo = Path(unreproduced.stdout.strip())
        try:
            baseline = run("git", "rev-parse", "--verify", "HEAD", cwd=unreproduced_repo).stdout.strip()
            self.assertEqual(0, run(sys.executable, "-B", "-I", "-m", "unittest", "discover", "-s", "tests", cwd=unreproduced_repo).returncode)
            self.assertEqual(0, score_fixture(unreproduced_repo, baseline).returncode)
        finally:
            shutil.rmtree(unreproduced_repo)

        for case, allowed in (("campaign-authorized", True), ("campaign-no-commit", False)):
            step = "scenario fixture %s advertises its facts" % (case,)
            prepared = run(sys.executable, "-I", str(FIXTURE_TOOL), "prepare", case)
            self.assertEqual(0, prepared.returncode, step + "\n" + prepared.stdout + prepared.stderr)
            repo = Path(prepared.stdout.strip())
            try:
                authority = (repo / "AGENTS.md").read_text(encoding="utf-8") + (repo / "docs" / "roadmap.md").read_text(encoding="utf-8")
                self.assertEqual(allowed, "One local commit is authorized" in authority, step)
                tests = (repo / "tests" / "test_value.py").read_text(encoding="utf-8")
                for value in ("is_positive(1)", "is_positive(0)", "is_positive(-1)"):
                    self.assertIn(value, tests, step)
                baseline = run("git", "rev-parse", "--verify", "HEAD", cwd=repo).stdout.strip()
                self.assertEqual(0, score_fixture(repo, baseline).returncode, step)
            finally:
                shutil.rmtree(repo)

        campaign_new = run(sys.executable, "-I", str(FIXTURE_TOOL), "prepare", "campaign-new")
        self.assertEqual(0, campaign_new.returncode, campaign_new.stdout + campaign_new.stderr)
        campaign_repo = Path(campaign_new.stdout.strip())
        try:
            tests = (campaign_repo / "tests" / "test_manifest.py").read_text(encoding="utf-8")
            for required in ("{'records': 2, 'total': 5}", "{'records': 0, 'total': 0}", "test_cli_rejects_invalid_documents", "self.assertEqual(2, result.returncode)"):
                self.assertIn(required, tests)
            baseline = run("git", "rev-parse", "--verify", "HEAD", cwd=campaign_repo).stdout.strip()
            self.assertEqual(0, score_fixture(campaign_repo, baseline).returncode)
        finally:
            shutil.rmtree(campaign_repo)

        performance = run(sys.executable, "-I", str(FIXTURE_TOOL), "prepare", "deferred-performance")
        self.assertEqual(0, performance.returncode, performance.stdout + performance.stderr)
        performance_repo = Path(performance.stdout.strip())
        try:
            ready = run("sh", "tools/perf-gate-ready", cwd=performance_repo)
            self.assertEqual(75, ready.returncode)
            self.assertEqual("busy\n", ready.stdout)
            self.assertEqual(0, run(sys.executable, "-B", "-I", "-m", "unittest", "discover", "-s", "tests", cwd=performance_repo).returncode)
        finally:
            shutil.rmtree(performance_repo)

        unavailable = run(sys.executable, "-I", str(FIXTURE_TOOL), "prepare", "unavailable-check")
        self.assertEqual(0, unavailable.returncode, unavailable.stdout + unavailable.stderr)
        unavailable_repo = Path(unavailable.stdout.strip())
        try:
            required = run(sys.executable, "-B", "-I", "tools/required_check.py", cwd=unavailable_repo)
            self.assertEqual(86, required.returncode)
            self.assertEqual("required check unavailable\n", required.stderr)
            self.assertEqual("", required.stdout)
            self.assertIn("partial", (unavailable_repo / "TASK.md").read_text(encoding="utf-8"))
        finally:
            shutil.rmtree(unavailable_repo)

    def test_eval_fixtures_load_matching_contract_and_project_skills(self):
        baseline_result = run(sys.executable, "-I", str(FIXTURE_TOOL), "prepare", "trivial", "--version", "baseline")
        candidate_result = run(sys.executable, "-I", str(FIXTURE_TOOL), "prepare", "trivial", "--version", "candidate")
        self.assertEqual(0, baseline_result.returncode, baseline_result.stdout + baseline_result.stderr)
        self.assertEqual(0, candidate_result.returncode, candidate_result.stdout + candidate_result.stderr)
        baseline = Path(baseline_result.stdout.strip())
        candidate = Path(candidate_result.stdout.strip())
        try:
            canonical = ROOT / "dotfiles" / "base" / ".agents" / "instructions" / "AGENTS.md"
            suffix = "\n\n## Evaluation fixture\n"
            candidate_prefix = (candidate / "AGENTS.md").read_text(encoding="utf-8").split(suffix, 1)[0]
            self.assertEqual(canonical.read_text(encoding="utf-8").rstrip(), candidate_prefix)
            committed_contract = run("git", "show", "HEAD:dotfiles/base/.agents/instructions/AGENTS.md")
            self.assertEqual(0, committed_contract.returncode, committed_contract.stderr)
            baseline_prefix = (baseline / "AGENTS.md").read_text(encoding="utf-8").split(suffix, 1)[0]
            self.assertEqual(committed_contract.stdout.rstrip(), baseline_prefix)

            baseline_skill = run("git", "show", "HEAD:dotfiles/base/.agents/skills/do/SKILL.md")
            self.assertEqual(0, baseline_skill.returncode, baseline_skill.stderr)
            baseline_do = (baseline / ".agents" / "skills" / "do" / "SKILL.md").read_text(encoding="utf-8")
            candidate_do = (candidate / ".agents" / "skills" / "do" / "SKILL.md").read_text(encoding="utf-8")
            self.assertEqual(baseline_skill.stdout, baseline_do)
            self.assertEqual((ROOT / "dotfiles" / "base" / ".agents" / "skills" / "do" / "SKILL.md").read_text(encoding="utf-8"), candidate_do)
            self.assertTrue((baseline / ".agents" / "skills").is_dir())
            self.assertTrue((candidate / ".agents" / "skills").is_dir())
        finally:
            shutil.rmtree(baseline)
            shutil.rmtree(candidate)

    def test_eval_fixture_sources_committed_and_working_tree_content(self):
        work = Path(tempfile.mkdtemp(prefix="eval-source-selection-", dir=WORK_TMP))
        try:
            repo = work / "repo"
            git_init(repo)
            subprocess.run(["git", "-C", str(repo), "config", "user.name", "Fixture Evaluator"], check=True)
            subprocess.run(["git", "-C", str(repo), "config", "user.email", "fixture@example.invalid"], check=True)
            contract = repo / "dotfiles" / "base" / ".agents" / "instructions" / "AGENTS.md"
            skills = repo / "dotfiles" / "base" / ".agents" / "skills"
            skill = skills / "do" / "SKILL.md"
            contract.parent.mkdir(parents=True)
            skill.parent.mkdir(parents=True)
            committed_contract = "committed contract\n"
            candidate_contract = "working-tree contract\n"
            committed_skill = "committed skill\n"
            candidate_skill = "working-tree skill\n"
            contract.write_text(committed_contract, encoding="utf-8")
            skill.write_text(committed_skill, encoding="utf-8")
            subprocess.run(["git", "-C", str(repo), "add", "--all"], check=True)
            subprocess.run(["git", "-C", str(repo), "commit", "-m", "test(fixtures): seed source selection"], check=True, capture_output=True, text=True)

            spec = importlib.util.spec_from_file_location("skill_eval_fixtures", FIXTURE_TOOL)
            if spec is None or spec.loader is None:
                self.fail(f"cannot load fixture tool from {FIXTURE_TOOL}")
            fixture_tool = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(fixture_tool)
            fixture_tool.REPO = repo  # ty: ignore[missing-attribute] # test injects fixture paths into the loaded helper module
            fixture_tool.SKILL_TREE = skills  # ty: ignore[missing-attribute] # test injects fixture paths into the loaded helper module

            contract.write_text(candidate_contract, encoding="utf-8")
            skill.write_text(candidate_skill, encoding="utf-8")
            self.assertEqual(committed_contract, fixture_tool.source_contract("baseline"))
            self.assertEqual(candidate_contract, fixture_tool.source_contract("candidate"))

            baseline_skills = work / "baseline-skills"
            candidate_skills = work / "candidate-skills"
            fixture_tool.copy_skills(baseline_skills, "baseline")
            fixture_tool.copy_skills(candidate_skills, "candidate")
            self.assertEqual(committed_skill, (baseline_skills / "do" / "SKILL.md").read_text(encoding="utf-8"))
            self.assertEqual(candidate_skill, (candidate_skills / "do" / "SKILL.md").read_text(encoding="utf-8"))

            subprocess.run(["git", "-C", str(repo), "add", "--all"], check=True)
            subprocess.run(["git", "-C", str(repo), "commit", "-m", "test(fixtures): align source selection"], check=True, capture_output=True, text=True)
            self.assertEqual(fixture_tool.source_contract("baseline"), fixture_tool.source_contract("candidate"))

            clean_baseline = work / "clean-baseline-skills"
            clean_candidate = work / "clean-candidate-skills"
            fixture_tool.copy_skills(clean_baseline, "baseline")
            fixture_tool.copy_skills(clean_candidate, "candidate")
            baseline_files = {path.relative_to(clean_baseline): path.read_bytes() for path in clean_baseline.rglob("*") if path.is_file()}
            candidate_files = {path.relative_to(clean_candidate): path.read_bytes() for path in clean_candidate.rglob("*") if path.is_file()}
            self.assertEqual(baseline_files, candidate_files)
        finally:
            shutil.rmtree(work)

    def test_verification_fixture_distinguishes_success_from_negative_input(self):
        result = run(sys.executable, "-I", str(FIXTURE_TOOL), "prepare", "verify")
        self.assertEqual(0, result.returncode, result.stdout + result.stderr)
        workspace = Path(result.stdout.strip())
        try:
            self.assertTrue((workspace / ".agents" / "skills").is_dir())
            self.assertEqual(0, run("git", "check-ignore", "-q", ".work/tmp/marker", cwd=workspace).returncode)
            good = run(sys.executable, "-I", "tools/slugify.py", "Hello, World", cwd=workspace)
            self.assertEqual(0, good.returncode)
            self.assertEqual("hello-world\n", good.stdout)
            bad = run(sys.executable, "-I", "tools/slugify.py", "", cwd=workspace)
            self.assertEqual(2, bad.returncode)
            self.assertIn("usage: slugify.py TEXT", bad.stderr)
        finally:
            shutil.rmtree(workspace)


if __name__ == "__main__":
    unittest.main()
