#!/usr/bin/env python3
from __future__ import annotations

import errno
import hashlib
import json
import os
from pathlib import Path
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import textwrap
import unittest
from typing import Any

TOOL = Path(__file__).with_name("docs-refresh-audit.py")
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
                                input=data, capture_output=True, check=True, timeout=15)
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
                                env={**self.env, **(env or {})}, capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return json.loads(result.stdout if result.stdout else result.stderr)

    def compare(self, *allow: str, status: int = 0) -> dict[str, Any]:
        args = ["compare", "--base", self.base, "--candidate", "HEAD"]
        for path in allow: args.extend(["--allow", path])
        return self.run_tool(*args, status=status)

    def probe(self, code: str) -> dict[str, Any]:
        setup = """
import importlib.util
import json
import os
from pathlib import Path
import sys
from unittest import mock
spec = importlib.util.spec_from_file_location('audit', sys.argv[1])
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)
root = Path(sys.argv[2])
"""
        result = subprocess.run([sys.executable, "-I", "-c", setup + textwrap.dedent(code), str(TOOL), str(self.root)],
                                env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return json.loads(result.stdout)

    def test_inventory_rejects_leaf_substitution_before_open(self) -> None:
        self.write("target.md", "Original content.\n")
        self.save()
        (Path(self.tmp.name) / "outside.md").write_text("Outside content.\n")
        for replacement in ("symlink", "fifo", "directory", "regular"):
            with self.subTest(replacement=replacement):
                result = self.probe("replacement = " + repr(replacement) + "\n" + textwrap.dedent(r"""
                    target = root / 'target.md'
                    real_stat = os.stat
                    swapped = False
                    def stat_then_swap(path, *args, **kwargs):
                        global swapped
                        info = real_stat(path, *args, **kwargs)
                        if Path(path).name == 'target.md' and kwargs.get('follow_symlinks') is False and not swapped:
                            swapped = True
                            target.unlink()
                            if replacement == 'symlink': target.symlink_to(root.parent / 'outside.md')
                            elif replacement == 'fifo': os.mkfifo(target)
                            elif replacement == 'directory': target.mkdir()
                            else: target.write_text('Replacement content.\n')
                        return info
                    with mock.patch.object(os, 'stat', stat_then_swap):
                        result, status = audit.inventory(root, [], False)
                    assert swapped
                    print(json.dumps({'status': status, **result}))
                """))
                self.assertEqual(result["status"], 1)
                row = next(row for row in result["files"] if row["path"] == "target.md")
                self.assertIsNone(row["bytes"])
                self.assertIsNone(row["sha256"])
                target = self.root / "target.md"
                if replacement == "directory": target.rmdir()
                else: target.unlink()
                self.write("target.md", "Original content.\n")

    def test_inventory_rejects_parent_replacement_before_and_after_open(self) -> None:
        self.write("docs/target.md", "Original content.\n")
        self.save()
        outside = Path(self.tmp.name) / "outside"
        outside.mkdir()
        (outside / "target.md").write_text("Outside content.\n")
        for boundary in ("docs", "target.md"):
            with self.subTest(boundary=boundary):
                result = self.probe("boundary = " + repr(boundary) + "\n" + textwrap.dedent("""
                    real_open = os.open
                    swapped = False
                    def open_after_swap(path, *args, **kwargs):
                        global swapped
                        if path == boundary and kwargs.get('dir_fd') is not None and not swapped:
                            swapped = True
                            (root / 'docs').rename(root / 'detached')
                            (root / 'docs').symlink_to(root.parent / 'outside')
                        return real_open(path, *args, **kwargs)
                    with mock.patch.object(os, 'open', open_after_swap):
                        result, status = audit.inventory(root, [], False)
                    assert swapped
                    print(json.dumps({'status': status, **result}))
                """))
                self.assertEqual(result["status"], 1)
                row = next(row for row in result["files"] if row["path"] == "docs/target.md")
                self.assertIsNone(row["sha256"])
                (self.root / "docs").unlink()
                (self.root / "detached").rename(self.root / "docs")

    def test_inventory_detects_edits_growth_and_replacement_during_reads(self) -> None:
        self.write("target.md", "Original content.\n")
        self.save()
        for change in ("edit", "grow", "replace"):
            with self.subTest(change=change):
                result = self.probe("change = " + repr(change) + "\n" + textwrap.dedent(r"""
                    target = root / 'target.md'
                    before = target.stat()
                    real_read = os.read
                    changed = False
                    def read_then_edit(fd, size):
                        global changed
                        chunk = real_read(fd, size)
                        info = os.fstat(fd)
                        if chunk and (info.st_dev, info.st_ino) == (before.st_dev, before.st_ino) and not changed:
                            changed = True
                            if change == 'replace': target.rename(root / 'old.md')
                            if change == 'grow':
                                with target.open('a') as output: output.write('Grown content.')
                            else: target.write_text('Modified content.\n')
                        return chunk
                    with mock.patch.object(os, 'read', read_then_edit):
                        result, status = audit.inventory(root, [], False)
                    assert changed
                    print(json.dumps({'status': status, **result}))
                """))
                self.assertEqual(result["status"], 1)
                row = next(row for row in result["files"] if row["path"] == "target.md")
                self.assertIsNone(row["bytes"])
                self.assertIsNone(row["sha256"])
                self.write("target.md", "Original content.\n")

    def test_streamed_inventory_preserves_utf8_boundaries_and_complete_hashes(self) -> None:
        prefix = b"a" * 65535
        cases = {"valid.md": (prefix + "é".encode(), True), "incomplete.md": (prefix + b"\xc3", False),
                 "invalid.md": (prefix + b"\xc3x", False), "nul.md": (prefix + b"\0", False), "empty.md": (b"", True)}
        for name, (data, _) in cases.items(): self.write(name, data)
        self.save()
        rows = {row["path"]: row for row in self.run_tool("inventory")["files"]}
        for name, (data, valid) in cases.items():
            with self.subTest(path=name):
                self.assertEqual(rows[name]["utf8_text"], valid)
                self.assertEqual(rows[name]["bytes"], len(data))
                self.assertEqual(rows[name]["sha256"], hashlib.sha256(data).hexdigest())

    def test_inventory_byte_limit_rejects_sparse_files_and_accepts_exact_size(self) -> None:
        self.write("target.md", "Initial text.")
        self.save()
        with (self.root / "target.md").open("r+b") as output: output.truncate(17 * 1024 * 1024)
        result = self.run_tool("inventory", status=1)
        row = next(row for row in result["files"] if row["path"] == "target.md")
        self.assertIsNone(row["bytes"])
        self.assertIsNone(row["sha256"])
        self.assertIn("max-bytes", row["error"])
        self.write("target.md", "é" * 16)
        self.assertEqual(self.run_tool("inventory", "--max-bytes", "32")["errors"], 0)
        self.assertEqual(self.run_tool("inventory", "--max-bytes", "31", status=1)["errors"], 1)

    def test_inventory_round_trips_non_utf8_paths_and_link_targets(self) -> None:
        name = os.fsdecode(b"bad-\xff.md")
        target = b"target-\xfe"
        try:
            self.write(name, "safe")
        except OSError as error:
            if error.errno != errno.EILSEQ:
                raise
            self.skipTest("the filesystem rejects non-UTF-8 file names")
        os.symlink(target, os.fsencode(self.root / "alias.md"))
        self.save()
        rows = {row["path"]: row for row in self.run_tool("inventory")["files"]}
        self.assertEqual(os.fsencode(rows[name]["path"]), b"bad-\xff.md")
        self.assertEqual(os.fsencode(rows["alias.md"]["link_target"]), target)
        self.assertEqual(rows["alias.md"]["sha256"], hashlib.sha256(target).hexdigest())

    def test_inventory_rejects_a_conflict_outside_the_candidate_paths(self) -> None:
        oid = self.git("rev-parse", "HEAD:main.py")
        self.git("update-index", "--force-remove", "main.py")
        self.git("update-index", "--index-info", data=f"100644 {oid} 1\tmain.py\n100644 {oid} 2\tmain.py\n".encode())
        result = self.run_tool("inventory", status=2)
        self.assertIn("conflicted index", result["error"])

    def test_git_output_limit_fails_without_returning_a_prefix(self) -> None:
        self.write("target.md", "x" * 32)
        self.save()
        result = self.probe("""
            oid = audit.git(root, 'rev-parse', 'HEAD:target.md').decode().strip()
            try: audit.git(root, 'cat-file', 'blob', oid, max_output=31)
            except ValueError as error: print(json.dumps({'error': str(error)}))
            else: raise AssertionError('oversized output was accepted')
        """)
        self.assertIn("stdout", result["error"])

    def test_initialization_interrupt_reaps_git_before_leaving_its_context(self) -> None:
        result = self.probe("""
            from contextlib import contextmanager
            import signal
            real_popen = audit.subprocess.Popen
            real_monotonic = audit.time.monotonic
            statuses = []
            interrupted = False
            @contextmanager
            def owned_child(_command, **kwargs):
                with real_popen([sys.executable, '-I', '-c', 'import signal; signal.pause()'], **kwargs) as child:
                    try:
                        yield child
                    finally:
                        statuses.append(child.poll())
                        if child.poll() is None: child.kill()
                        child.wait(timeout=5)
            def interrupt_initialization():
                global interrupted
                if not interrupted:
                    interrupted = True
                    os.kill(os.getpid(), signal.SIGTERM)
                return real_monotonic()
            signal.signal(signal.SIGTERM, audit.interrupt)
            with mock.patch.object(audit.subprocess, 'Popen', owned_child):
                with mock.patch.object(audit.time, 'monotonic', interrupt_initialization):
                    try: audit.git(root, 'rev-parse', '--show-toplevel')
                    except audit.Interrupted as error: signum = error.signum
                    else: raise AssertionError('initialization was not interrupted')
            print(json.dumps({'signal': signum, 'statuses_before_fixture_cleanup': statuses}))
        """)
        self.assertEqual(result["signal"], signal.SIGTERM)
        self.assertEqual(result["statuses_before_fixture_cleanup"], [-signal.SIGKILL])

    def test_interrupt_after_fork_reaps_child_before_popen_returns(self) -> None:
        result = self.probe("""
            import signal
            real_fork_exec = audit.subprocess._fork_exec
            pids = []
            def fork_then_interrupt(*args):
                arguments = list(args)
                arguments[0] = [sys.executable, '-I', '-c', 'import signal; signal.alarm(5); signal.pause()']
                arguments[1] = (os.fsencode(sys.executable),)
                pid = real_fork_exec(*arguments)
                pids.append(pid)
                os.kill(os.getpid(), signal.SIGTERM)
                return pid
            previous = signal.signal(signal.SIGTERM, audit.interrupt)
            child_reaped = False
            try:
                with mock.patch.object(audit.subprocess, '_fork_exec', fork_then_interrupt):
                    try: audit.git(root, 'rev-parse', '--show-toplevel')
                    except audit.Interrupted as error: signum = error.signum
                    else: raise AssertionError('child acquisition was not interrupted')
                assert len(pids) == 1
                try: os.waitpid(pids[0], os.WNOHANG)
                except ChildProcessError: child_reaped = True
            finally:
                signal.signal(signal.SIGTERM, previous)
                for pid in pids:
                    try:
                        observed, _ = os.waitpid(pid, os.WNOHANG)
                        if observed == 0:
                            os.kill(pid, signal.SIGKILL)
                            os.waitpid(pid, 0)
                    except (ChildProcessError, ProcessLookupError): pass
            print(json.dumps({'signal': signum, 'child_reaped_before_fixture_cleanup': child_reaped}))
        """)
        self.assertEqual(result["signal"], signal.SIGTERM)
        self.assertTrue(result["child_reaped_before_fixture_cleanup"])

    def test_interrupts_reap_the_owned_git_child_and_preserve_signal_status(self) -> None:
        ready_path = Path(self.tmp.name) / "ready"
        os.mkfifo(ready_path)
        shim_dir = Path(self.tmp.name) / "bin"
        shim_dir.mkdir()
        shim = shim_dir / "git"
        shim.write_text(f"#!{sys.executable}\nimport os, signal\nwith open({str(ready_path)!r}, 'w') as out:\n    print(os.getpid(), file=out, flush=True)\nsignal.pause()\n")
        shim.chmod(0o755)
        for signum in (signal.SIGINT, signal.SIGTERM):
            with self.subTest(signal=signum):
                ready_fd = os.open(ready_path, os.O_RDWR | os.O_NONBLOCK)
                try:
                    env = {**self.env, "PATH": str(shim_dir) + os.pathsep + self.env["PATH"]}
                    with subprocess.Popen([sys.executable, "-I", str(TOOL), "inventory", "--root", str(self.root)],
                                          env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as process:
                        try:
                            self.assertTrue(select.select([ready_fd], [], [], 5)[0], "Git fixture did not become ready")
                            child_pid = int(os.read(ready_fd, 128))
                            process.send_signal(signum)
                            output, errors = process.communicate(timeout=5)
                            self.assertEqual(process.returncode, -signum, errors)
                            self.assertEqual(output, "")
                            self.assertIn("interrupted", errors)
                            self.assertNotIn("Traceback", errors)
                            with self.assertRaises(ProcessLookupError): os.kill(child_pid, 0)
                        finally:
                            if process.poll() is None: process.kill()
                            process.wait()
                finally:
                    os.close(ready_fd)
        self.assertEqual(self.run_tool("inventory")["errors"], 0)

    def test_interruption_stops_output_to_an_undrained_pipe(self) -> None:
        code = """
import importlib.util
import os
import signal
import sys
spec = importlib.util.spec_from_file_location('audit', sys.argv[1])
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)
signal.signal(signal.SIGTERM, audit.interrupt)
try: audit.write_output('x' * (4 * 1024 * 1024), sys.stdout)
except audit.Interrupted as error:
    signal.signal(error.signum, signal.SIG_DFL)
    os.kill(os.getpid(), error.signum)
"""
        with subprocess.Popen([sys.executable, "-I", "-c", code, str(TOOL)], env=self.env,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
            try:
                assert process.stdout is not None
                self.assertTrue(select.select([process.stdout], [], [], 5)[0], "output did not begin")
                self.assertIsNone(process.poll())
                process.send_signal(signal.SIGTERM)
                process.wait(timeout=5)
                self.assertEqual(process.returncode, -signal.SIGTERM)
            finally:
                if process.poll() is None: process.kill()
                process.wait()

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

    def test_inventory_does_not_execute_local_or_global_fsmonitor_hooks(self) -> None:
        hook = Path(self.tmp.name) / "fsmonitor-hook"
        hook.write_text('#!/bin/sh\nprintf ran > "$0.marker"\nprintf "1\\0"\n')
        hook.chmod(0o755)
        marker = hook.with_name(hook.name + ".marker")
        config_home = Path(self.tmp.name) / "config-home"
        (config_home / "git").mkdir(parents=True)
        self.git("config", "--file", str(config_home / "git/config"), "core.fsmonitor", str(hook))
        for source in ("local", "global"):
            with self.subTest(source=source):
                marker.unlink(missing_ok=True)
                if source == "local": self.git("config", "core.fsmonitor", str(hook))
                env = {} if source == "local" else {"XDG_CONFIG_HOME": str(config_home)}
                try:
                    self.assertEqual(self.run_tool("inventory", env=env)["errors"], 0)
                    self.assertFalse(marker.exists(), f"{source} fsmonitor hook executed")
                finally:
                    if source == "local": self.git("config", "--unset", "core.fsmonitor")

    def test_local_worktree_config_cannot_redirect_to_a_clean_decoy(self) -> None:
        decoy = Path(self.tmp.name) / "decoy"
        shutil.copytree(self.root, decoy)
        self.write("main.py", "print('changed source')\n")
        self.save()
        self.git("config", "core.worktree", str(decoy))
        for args in (("inventory",), ("compare", "--base", self.base, "--candidate", "HEAD")):
            with self.subTest(command=args[0]):
                self.run_tool(*args, status=2)

    def test_missing_promisor_blob_does_not_execute_remote_transport(self) -> None:
        self.write("AGENTS.md", "Changed instructions.\n")
        self.save()
        oid = self.git("rev-parse", "HEAD:AGENTS.md")
        hook = Path(self.tmp.name) / "fetch-hook"
        hook.write_text('#!/bin/sh\nprintf ran > "$0.marker"\nexit 1\n')
        hook.chmod(0o755)
        self.git("config", "remote.origin.url", "ext::" + str(hook))
        self.git("config", "remote.origin.promisor", "true")
        self.git("config", "extensions.partialClone", "origin")
        self.git("config", "protocol.ext.allow", "always")
        (self.root / ".git/objects" / oid[:2] / oid[2:]).unlink()
        self.run_tool("compare", "--base", self.base, "--candidate", "HEAD", "--allow", "AGENTS.md", status=2,
                      env={"GIT_NO_LAZY_FETCH": "0", "GIT_ALLOW_PROTOCOL": "ext"})
        self.assertFalse(hook.with_name(hook.name + ".marker").exists(), "Git attempted a lazy fetch")

    def test_local_grafts_cannot_replace_the_requested_parent(self) -> None:
        self.write("main.py", "print('changed source')\n")
        candidate = self.save()
        false_parent = self.git("commit-tree", "HEAD^{tree}", "-m", "same candidate tree")
        (self.root / ".git/info/grafts").write_text(f"{candidate} {false_parent}\n")
        result = self.run_tool("compare", "--base", "HEAD^", "--candidate", "HEAD", status=1)
        self.assertEqual(result["base"], self.base)
        self.assertEqual(result["candidate"], candidate)
        self.assertEqual([row["path"] for row in result["differences"]], ["main.py"])

    def test_local_config_cannot_suppress_ambiguous_revision_errors(self) -> None:
        self.git("tag", "conflict")
        self.write("main.py", "print('changed source')\n")
        self.save()
        self.git("branch", "conflict")
        self.git("config", "core.warnAmbiguousRefs", "false")
        self.run_tool("compare", "--base", self.base, "--candidate", "conflict", status=2)

    def test_malformed_tree_records_fail_closed(self) -> None:
        docs = self.git("rev-parse", "HEAD:AGENTS.md")
        source = self.git("rev-parse", "HEAD:main.py")
        changed = self.git("hash-object", "-w", "--stdin", data=b"changed source\n")

        def entry(mode: str, name: str, oid: str) -> bytes:
            return mode.encode() + b" " + os.fsencode(name) + b"\0" + bytes.fromhex(oid)

        doc_entry = entry("100644", "AGENTS.md", docs)
        source_entry = entry("100644", "main.py", source)
        malformed = {
            "duplicate": doc_entry + entry("100644", "main.py", changed) + source_entry,
            "noncanonical mode": doc_entry + entry("100664", "main.py", source),
            "unsorted": source_entry + doc_entry,
            "dot path": entry("100644", "./AGENTS.md", docs) + source_entry,
            "parent path": entry("100644", "../AGENTS.md", docs) + source_entry,
            "slash in tree name": doc_entry + entry("100644", "docs/guide.md", docs) + source_entry,
        }
        for label, raw in malformed.items():
            with self.subTest(case=label):
                tree = self.git("hash-object", "-t", "tree", "--literally", "-w", "--stdin", data=raw)
                candidate = self.git("commit-tree", tree, "-p", self.base, "-m", "malformed tree")
                self.run_tool("compare", "--base", self.base, "--candidate", candidate, status=2)

    def test_canonical_sha1_and_sha256_trees_with_nested_empty_subtrees(self) -> None:
        for object_format in ("sha1", "sha256"):
            with self.subTest(object_format=object_format):
                self.root = Path(self.tmp.name) / object_format
                self.root.mkdir()
                self.git("init", "-q", "--object-format=" + object_format)
                self.git("config", "user.name", "Audit Fixture")
                self.git("config", "user.email", "audit@example.invalid")
                self.git("config", "commit.gpgsign", "false")
                self.write("a/guide.md", "Original guide.\n")
                self.write("a.txt", "A filename sorted before the directory.\n")
                self.save()
                empty = self.git("mktree", data=b"")
                nested = self.git("mktree", data=f"040000 tree {empty}\tinner\n".encode())

                def with_empty_subtree(nested_tree: str = nested) -> str:
                    original = self.git("ls-tree", "HEAD")
                    return self.git("mktree", data=f"{original}\n040000 tree {nested_tree}\tempty\n".encode())

                base = self.git("commit-tree", with_empty_subtree(), "-m", "nested empty subtree")
                self.write("a/guide.md", "Updated guide.\n")
                self.save()
                candidate = self.git("commit-tree", with_empty_subtree(), "-p", base, "-m", "text update")
                result = self.run_tool("compare", "--base", base, "--candidate", candidate, "--allow", "a/guide.md")
                self.assertEqual(len(result["candidate"]), 40 if object_format == "sha1" else 64)
                self.assertTrue(result["text_only"])
                self.assertEqual([row["path"] for row in result["differences"]], ["a/guide.md"])
                result = self.run_tool("compare", "--base", candidate, "--candidate", "HEAD", status=1)
                self.assertEqual([row["path"] for row in result["differences"]], ["empty/inner"])

    def test_compare_byte_limit_accepts_boundary_and_rejects_either_oversized_blob(self) -> None:
        self.write("AGENTS.md", "é" * 16)
        self.save()
        for base, candidate in ((self.base, "HEAD"), ("HEAD", self.base)):
            with self.subTest(base=base):
                args = ("compare", "--base", base, "--candidate", candidate, "--allow", "AGENTS.md")
                accepted = self.run_tool(*args, "--max-bytes", "32")
                self.assertTrue(accepted["text_only"])
                self.assertEqual(accepted["max_bytes"], 32)
                rejected = self.run_tool(*args, "--max-bytes", "31", status=1)
                self.assertFalse(rejected["text_only"])
                self.assertTrue(rejected["differences"][0]["violations"])

    def test_byte_limit_requires_a_positive_integer(self) -> None:
        for command in (("inventory",), ("compare", "--base", self.base, "--candidate", "HEAD")):
            for value in ("0", "-1", "nope", "1.5"):
                with self.subTest(command=command[0], value=value):
                    result = subprocess.run([sys.executable, "-I", str(TOOL), *command, "--root", str(self.root),
                                             "--max-bytes", value], env=self.env, capture_output=True, text=True, timeout=20)
                    self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                    self.assertEqual(result.stdout, "")
                    self.assertIn("--max-bytes", result.stderr)
                    self.assertNotIn("Traceback", result.stderr)


if __name__ == "__main__":
    unittest.main()
