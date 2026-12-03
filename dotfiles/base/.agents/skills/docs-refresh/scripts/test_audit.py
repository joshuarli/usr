#!/usr/bin/env python3
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from typing import Any

TOOL = Path(__file__).with_name("audit.py")
ROOT = Path(__file__).resolve().parents[6]


class AuditTests(unittest.TestCase):
    def setUp(self) -> None:
        scratch = ROOT / ".work/tmp"
        scratch.mkdir(parents=True, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(prefix="docs-audit-", dir=scratch)
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name) / "repo"
        self.root.mkdir()
        self.env = {name: value for name, value in os.environ.items() if not name.startswith("GIT_")}
        self.git("init", "-q")
        self.git("config", "user.name", "Audit Fixture")
        self.git("config", "user.email", "audit@example.invalid")
        self.git("config", "commit.gpgsign", "false")
        self.git("config", "core.filemode", "true")
        self.write("AGENTS.md", "Read the code.\n")
        self.write("main.py", "print('ok')\n")
        self.base = self.save()

    def git(self, *args: str, data: bytes | None = None) -> str:
        result = subprocess.run(["git", "-C", str(self.root), *args], env=self.env,
                                input=data, capture_output=True, check=True)
        return result.stdout.decode().strip()

    def write(self, path: str, data: str | bytes) -> None:
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data.encode() if isinstance(data, str) else data)

    def save(self) -> str:
        self.git("add", "-A")
        self.git("-c", "core.hooksPath=/dev/null", "commit", "-qm", "fixture")
        return self.git("rev-parse", "HEAD")

    def run_tool(self, *args: str, status: int = 0, root: Path | None = None,
                 env: dict[str, str] | None = None) -> dict[str, Any]:
        result = subprocess.run([sys.executable, "-I", str(TOOL), *args, "--root", str(root or self.root)],
                                env={**self.env, **(env or {})}, capture_output=True, text=True)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return json.loads(result.stdout if result.stdout else result.stderr)

    def compare(self, *allow: str, status: int = 0) -> dict[str, Any]:
        args = ["compare", "--base", self.base, "--candidate", "HEAD"]
        for path in allow: args.extend(["--allow", path])
        return self.run_tool(*args, status=status)

    def test_inventory_hidden_rules_skills_unicode_and_exact_include(self) -> None:
        names = [".cursorrules", ".cursor/rules/context.mdc", ".github/instructions/python.instructions.md",
                 ".agents/skills/local/SKILL.md", ".agents/skills/local/references/guide.txt",
                 ".agents/skills/local/agents/openai.yaml", "rules/no-extension", ".clinerules/01-style", "docs/two words\nline.md"]
        for name in names: self.write(name, "é\n")
        self.write("policy.custom", "unique\n")
        self.write(".agents/skills/local/scripts/runner.py", "pass\n")
        self.save()
        self.write("AGENTS.md", "current worktree\n")
        result = self.run_tool("inventory", "--include", "policy.custom")
        rows = {row["path"]: row for row in result["files"]}
        self.assertEqual(set(rows), {*names, "AGENTS.md", "policy.custom"})
        self.assertEqual(rows[names[0]]["bytes"], 3)
        self.assertEqual(rows[names[0]]["sha256"], hashlib.sha256("é\n".encode()).hexdigest())
        self.assertEqual(rows["AGENTS.md"]["bytes"], len(b"current worktree\n"))
        self.assertEqual(rows["policy.custom"]["kind"], "explicit")

    def test_inventory_untracked_ignored_missing_and_binary(self) -> None:
        self.write(".gitignore", "ignored.md\n")
        self.write("binary.md", b"\0bad")
        self.save()
        self.write("draft.md", "draft")
        self.write("ignored.md", "ignored")
        self.assertNotIn("draft.md", [r["path"] for r in self.run_tool("inventory")["files"]])
        rows = {r["path"]: r for r in self.run_tool("inventory", "--untracked")["files"]}
        self.assertFalse(rows["draft.md"]["tracked"])
        self.assertFalse(rows["binary.md"]["utf8_text"])
        self.assertNotIn("ignored.md", rows)
        (self.root / "AGENTS.md").unlink()
        self.assertEqual(self.run_tool("inventory", status=1)["errors"], 1)

    def test_inventory_does_not_follow_symlinks_or_symlink_parents(self) -> None:
        outside = Path(self.tmp.name) / "outside"
        outside.mkdir()
        (outside / "secret.md").write_text("must not read this")
        os.symlink(outside / "secret.md", self.root / "alias.md")
        self.write("docs/secret.md", "safe")
        self.save()
        (self.root / "docs/secret.md").unlink()
        (self.root / "docs").rmdir()
        os.symlink(outside, self.root / "docs")
        rows = {r["path"]: r for r in self.run_tool("inventory", status=1)["files"]}
        self.assertEqual(rows["alias.md"]["file_type"], "symlink")
        self.assertEqual(rows["alias.md"]["sha256"], hashlib.sha256(os.fsencode(str(outside / "secret.md"))).hexdigest())
        self.assertIn("symlink parent", rows["docs/secret.md"]["error"])
        self.assertIsNone(rows["docs/secret.md"]["bytes"])

    def test_text_additions_deletions_and_whitespace_names_are_allowed(self) -> None:
        self.write("old-docs/guide.md", "Old guide.\n")
        self.base = self.save()
        (self.root / "AGENTS.md").unlink()
        (self.root / "old-docs/guide.md").unlink()
        self.write("docs/space tab\tnewline\n.md", "Only domain judgment.\n")
        self.save()
        result = self.compare("AGENTS.md", "old-docs/guide.md", "docs/space tab\tnewline\n.md")
        self.assertTrue(result["text_only"])
        self.assertEqual({d["status"] for d in result["differences"]}, {"added", "deleted"})

    def test_source_changes_and_missing_allowlist_paths_fail(self) -> None:
        self.write("AGENTS.md", "Shorter.\n")
        self.write("main.py", "print('different')\n")
        self.save()
        result = self.compare("AGENTS.md", status=1)
        self.assertFalse(result["text_only"])
        self.assertIn("outside text allowlist", result["differences"][1]["violations"])
        self.run_tool("compare", "--base", self.base, "--candidate", "HEAD", "--allow", "missing.md", status=2)

    def test_rename_requires_both_exact_paths_and_gitlinks_fail(self) -> None:
        (self.root / "AGENTS.md").rename(self.root / "renamed.md")
        self.save()
        self.assertFalse(self.compare("AGENTS.md", status=1)["text_only"])
        self.git("update-index", "--add", "--cacheinfo", "160000," + self.base + ",dependency")
        self.git("-c", "core.hooksPath=/dev/null", "commit", "-qm", "gitlink")
        result = self.compare("AGENTS.md", "renamed.md", "dependency", status=1)
        entry = next(d for d in result["differences"] if d["path"] == "dependency")
        self.assertIn("candidate: not a non-executable regular file", entry["violations"])

    def test_allowlist_cannot_excuse_binary_symlink_or_mode_changes(self) -> None:
        self.write("AGENTS.md", b"\0binary")
        self.write("not-utf8.md", b"\xff")
        os.symlink("AGENTS.md", self.root / "alias.md")
        (self.root / "main.py").chmod(0o755)
        self.save()
        result = self.compare("AGENTS.md", "not-utf8.md", "alias.md", "main.py", status=1)
        self.assertTrue(all(row["violations"] for row in result["differences"]))
        modes = next(d for d in result["differences"] if d["path"] == "main.py")
        self.assertIn("file mode changed", modes["violations"])

    def test_executable_content_change_still_fails(self) -> None:
        (self.root / "main.py").chmod(0o755)
        self.base = self.save()
        self.write("main.py", "print('different')\n")
        self.save()
        self.assertFalse(self.compare("main.py", status=1)["text_only"])

    def test_noncommit_ambiguous_and_escaping_arguments_fail(self) -> None:
        self.run_tool("compare", "--base", "HEAD:AGENTS.md", "--candidate", "HEAD", status=2)
        self.run_tool("compare", "--base", "HEAD", "--candidate", "HEAD", "--allow", "../AGENTS.md", status=2)
        self.run_tool("inventory", "--include", "/tmp/AGENTS.md", status=2)
        self.git("tag", "conflict")
        self.git("branch", "conflict")
        self.run_tool("compare", "--base", "conflict", "--candidate", "HEAD", status=2)

    def test_git_environment_cannot_redirect_the_requested_repository(self) -> None:
        decoy = Path(self.tmp.name) / "decoy"
        shutil.copytree(self.root, decoy)
        self.write("AGENTS.md", "Requested worktree.\n")
        self.write("main.py", "print('changed source')\n")
        candidate = self.save()
        injected_config = Path(self.tmp.name) / "injected.gitconfig"
        injected_config.write_text(f"[core]\n\tworktree = {decoy}\n")
        contexts = [
            {"GIT_DIR": str(decoy / ".git")},
            {"GIT_WORK_TREE": str(decoy)},
            {"GIT_COMMON_DIR": str(decoy / ".git")},
            {"GIT_DIR": str(decoy / ".git"), "GIT_WORK_TREE": str(decoy)},
            {"GIT_OBJECT_DIRECTORY": str(decoy / ".git/objects")},
            {"GIT_NAMESPACE": "decoy"},
            {"GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "core.worktree", "GIT_CONFIG_VALUE_0": str(decoy)},
            {"GIT_CONFIG_PARAMETERS": f"'core.worktree={decoy}'"},
            {"GIT_CONFIG": str(injected_config)},
            {"GIT_CONFIG_GLOBAL": str(injected_config)},
            {"GIT_CONFIG_SYSTEM": str(injected_config)},
        ]
        for context in contexts:
            with self.subTest(context=context):
                result = self.run_tool("compare", "--base", self.base, "--candidate", "HEAD", "--allow", "AGENTS.md",
                                       env=context, status=1)
                self.assertFalse(result["text_only"])
                self.assertEqual(result["candidate"], candidate)
                self.assertIn("main.py", [row["path"] for row in result["differences"]])
                rows = self.run_tool("inventory", env=context)["files"]
                self.assertEqual([row["path"] for row in rows], ["AGENTS.md"])
                self.assertEqual(rows[0]["sha256"], hashlib.sha256(b"Requested worktree.\n").hexdigest())

    def test_inventory_ignores_an_inherited_alternate_index(self) -> None:
        result = self.run_tool("inventory", env={"GIT_INDEX_FILE": str(Path(self.tmp.name) / "missing-index")})
        self.assertEqual([row["path"] for row in result["files"]], ["AGENTS.md"])
        self.assertEqual(result["errors"], 0)

    def test_compare_ignores_an_inherited_alternate_object_store(self) -> None:
        decoy = Path(self.tmp.name) / "decoy"
        shutil.copytree(self.root, decoy)
        (decoy / "AGENTS.md").write_text("Decoy instructions.\n")
        self.git("-C", str(decoy), "add", "AGENTS.md")
        self.git("-C", str(decoy), "-c", "core.hooksPath=/dev/null", "commit", "-qm", "decoy")
        candidate = self.git("-C", str(decoy), "rev-parse", "HEAD")
        self.run_tool("compare", "--base", self.base, "--candidate", candidate, "--allow", "AGENTS.md", status=2,
                      env={"GIT_ALTERNATE_OBJECT_DIRECTORIES": str(decoy / ".git/objects")})

    def test_linked_worktree_discovery_still_works(self) -> None:
        linked = Path(self.tmp.name) / "linked"
        self.git("-c", "core.hooksPath=/dev/null", "worktree", "add", "--detach", str(linked), self.base)
        self.assertTrue((linked / ".git").is_file())
        self.assertEqual([row["path"] for row in self.run_tool("inventory", root=linked)["files"]], ["AGENTS.md"])
        result = self.run_tool("compare", "--base", self.base, "--candidate", "HEAD", root=linked)
        self.assertTrue(result["text_only"])
        self.assertEqual(result["candidate"], self.base)

    def test_empty_subtree_additions_and_deletions_are_rejected(self) -> None:
        empty = self.git("mktree", data=b"")
        nested = self.git("mktree", data=f"040000 tree {empty}\tempty\n".encode())
        original = self.git("ls-tree", self.base)
        for path, tree_oid in (("extra", empty), ("extra/empty", nested)):
            with self.subTest(path=path):
                tree_oid = self.git("mktree", data=f"{original}\n040000 tree {tree_oid}\textra\n".encode())
                candidate = self.git("commit-tree", tree_oid, "-p", self.base, "-m", "empty subtree")
                for base, changed, status in ((self.base, candidate, "added"), (candidate, self.base, "deleted")):
                    result = self.run_tool("compare", "--base", base, "--candidate", changed, status=1)
                    self.assertFalse(result["text_only"])
                    self.assertEqual([row["path"] for row in result["differences"]], [path])
                    self.assertEqual(result["differences"][0]["status"], status)
                    self.assertIn("outside text allowlist", result["differences"][0]["violations"])


if __name__ == "__main__":
    unittest.main()
