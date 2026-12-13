#!/usr/bin/env python3
"""Structural and optional real-kernel checks for sbx."""

import argparse
import importlib.machinery
import importlib.util
import io
import os
import re
import socket
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from typing import Any, cast
from unittest import mock


SCRIPT = Path(__file__).parent / "base/.local/bin/sbx"
LOADER = importlib.machinery.SourceFileLoader("sbx", str(SCRIPT))
SPEC = importlib.util.spec_from_loader("sbx", cast(Any, LOADER))
assert SPEC is not None and SPEC.loader is not None
SBX = importlib.util.module_from_spec(SPEC)
sys.modules["sbx"] = SBX
SPEC.loader.exec_module(SBX)


class LocalFixture(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="sbx-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.project = self.home / "d/project"
        self.project.mkdir(parents=True)
        self.ro = self.root / "reference"
        self.rw = self.root / "other"
        self.ro.mkdir()
        self.rw.mkdir()

    def plan(self, *args, backend="Linux"):
        return SBX.parse(list(args), backend=backend, home=self.home, cwd=self.project)

    def make_sources(self):
        base = self.home / "usr/dotfiles/base"
        skill = base / ".agents/skills/review"
        skill.mkdir(parents=True)
        (skill / "SKILL.md").write_text("skill", encoding="utf-8")
        procedures = base / ".agents/instructions"
        procedures.mkdir(parents=True)
        (procedures / "owned-tools.md").write_text("procedure", encoding="utf-8")
        (procedures / "AGENTS.md").write_text("instructions", encoding="utf-8")
        claude = base / ".claude/agents"
        claude.mkdir(parents=True)
        (claude / "worker.md").write_text("worker", encoding="utf-8")
        return base


class PolicyTests(LocalFixture):
    def test_default_and_explicit_directory_grants(self):
        plan = self.plan("--ro", str(self.ro), "--rw", str(self.rw), "--", "echo", "ok")
        self.assertEqual(plan.command, ("echo", "ok"))
        self.assertEqual([(p.path, p.writable) for p in plan.grants], [
            (self.project, True), (self.ro, False), (self.rw, True)])

    def test_default_shell_per_platform(self):
        self.assertEqual(self.plan().command, ("/bin/sh",))
        self.assertEqual(self.plan(backend="Darwin").command, ("/bin/zsh",))

    def test_default_online_offline_explicit(self):
        self.assertFalse(self.plan().offline)
        self.assertTrue(self.plan("--offline").offline)

    def test_command_flag_not_interpreted_as_wrapper_option(self):
        self.assertFalse(self.plan("--", "printf", "--explain").explain)
        self.assertTrue(self.plan("--explain", "--", "printf", "hi").explain)

    def test_root_home_and_ancestor_rejected(self):
        for location in (self.home, self.root, Path("/")):
            with self.subTest(path=location), self.assertRaisesRegex(SBX.SandboxError, "host home"):
                SBX.parse([], backend="Linux", home=self.home, cwd=location)
            with self.subTest(extra=location), self.assertRaisesRegex(SBX.SandboxError, "host home"):
                self.plan("--ro", str(location))

    def test_overlap_rejected_regardless_of_order(self):
        sub = self.project / "sub"
        sub.mkdir()
        for args in (("--ro", str(sub)), ("--rw", str(self.home / "d")),
                     ("--ro", str(self.ro), "--rw", str(self.ro))):
            with self.subTest(args=args), self.assertRaisesRegex(SBX.SandboxError, "overlapping"):
                self.plan(*args)

    def test_symlink_alias_overlap_rejected(self):
        link = self.root / "alias"
        link.symlink_to(self.project, target_is_directory=True)
        with self.assertRaisesRegex(SBX.SandboxError, "overlapping"):
            self.plan("--ro", str(link))

    def test_explicit_symlink_grant_canonicalizes(self):
        link = self.root / "alias"
        link.symlink_to(self.ro, target_is_directory=True)
        self.assertEqual(self.plan("--ro", str(link)).grants[1].path, self.ro)

    def test_nonexistent_or_file_grant_rejected(self):
        regular = self.root / "file"
        regular.write_text("x", encoding="utf-8")
        for p in (regular, self.root / "missing"):
            with self.subTest(p=p), self.assertRaises(SBX.SandboxError):
                self.plan("--rw", str(p))

    def test_control_characters_in_grants_rejected(self):
        p = self.root / "evil\npath"
        p.mkdir()
        with self.assertRaisesRegex(SBX.SandboxError, "control character"):
            self.plan("--rw", str(p))

    def test_skills_absent_without_repo(self):
        self.assertIsNone(self.plan().sources)

    def test_skills_are_resolved_from_tracked_repo(self):
        base = self.make_sources()
        s = self.plan().sources
        self.assertEqual(s.skills, base / ".agents/skills")
        self.assertEqual(s.agent_instructions, base / ".agents/instructions")
        self.assertEqual(s.instructions, base / ".agents/instructions/AGENTS.md")
        self.assertEqual(s.claude_agents, base / ".claude/agents")
        self.assertIsNone(self.plan("--no-skills").sources)

    def test_broken_or_external_skill_source_rejected(self):
        base = self.make_sources()
        (base / ".agents/instructions/AGENTS.md").unlink()
        (base / ".agents/instructions/AGENTS.md").symlink_to(self.ro / "secret")
        (self.ro / "secret").write_text("nope", encoding="utf-8")
        with self.assertRaisesRegex(SBX.SandboxError, "outside usr"):
            self.plan()

    def test_sanitized_environment(self):
        with mock.patch.dict(os.environ, {"ANTHROPIC_API_KEY": "secret", "SSH_AUTH_SOCK": "/bad", "PYTHONPATH": "/evil", "TERM": "xterm"}):
            env = SBX.environment(self.home, "Linux")
        self.assertEqual(env["HOME"], str(self.home))
        self.assertEqual(env["TERM"], "xterm")
        for secret_name in ("ANTHROPIC_API_KEY", "SSH_AUTH_SOCK", "PYTHONPATH", "GITHUB_TOKEN", "DYLD_INSERT_LIBRARIES"):
            self.assertNotIn(secret_name, env)

    def test_missing_bwrap_fails_closed(self):
        with mock.patch.object(SBX.shutil, "which", return_value=None):
            with self.assertRaisesRegex(SBX.SandboxError, "required"):
                SBX.linux_command(self.plan())
        with mock.patch.object(SBX, "parse", return_value=self.plan()), \
             mock.patch.object(SBX.shutil, "which", return_value=None), \
             mock.patch.object(SBX.subprocess, "call") as call:
            self.assertEqual(SBX.main(["--offline"]), 1)
        call.assert_not_called()

    def test_linux_no_home_bind_and_private_namespaces(self):
        with mock.patch.object(SBX.shutil, "which", return_value="/usr/bin/bwrap"):
            argv = SBX.linux_command(self.plan("--ro", str(self.ro), "--offline"))
        self.assertEqual(argv[0], "/usr/bin/bwrap")
        for flag in ("--unshare-all", "--die-with-parent", "--new-session", "--clearenv", "--proc", "--dev", "--tmpfs", "--chdir"):
            self.assertIn(flag, argv)
        self.assertNotIn("--share-net", argv)
        bindings = [(argv[i], argv[i+1], argv[i+2]) for i in range(len(argv) - 2)
                    if argv[i] in ("--bind", "--ro-bind")]
        self.assertIn(("--bind", str(self.project), str(self.project)), bindings)
        self.assertIn(("--ro-bind", str(self.ro), str(self.ro)), bindings)
        self.assertFalse(any(source == str(self.home) for _, source, _ in bindings))
        self.assertIn(["--dir", str(self.home)], [argv[i:i+2] for i in range(len(argv)-1)])

    def test_linux_online_is_explicit_shared_network(self):
        with mock.patch.object(SBX.shutil, "which", return_value="/usr/bin/bwrap"):
            argv = SBX.linux_command(self.plan())
        self.assertIn("--share-net", argv)

    def test_linux_rejects_symlinked_git_root(self):
        (self.project / ".git").symlink_to(self.ro, target_is_directory=True)
        with mock.patch.object(SBX.shutil, "which", return_value="/usr/bin/bwrap"):
            with self.assertRaisesRegex(SBX.SandboxError, "symlinked .git"):
                SBX.linux_command(self.plan())

    def test_linux_git_root_protected(self):
        git = self.project / ".git"
        git.mkdir()
        with mock.patch.object(SBX.shutil, "which", return_value="/usr/bin/bwrap"):
            argv = SBX.linux_command(self.plan())
        self.assertIn(["--ro-bind", str(git), str(git)], [argv[i:i+3] for i in range(len(argv)-2)])

    def test_linux_prevents_alias_setup_inside_host_bind(self):
        self.make_sources()
        collision = self.home / ".config/opencode"
        collision.mkdir(parents=True)
        with mock.patch.object(SBX.shutil, "which", return_value="/usr/bin/bwrap"):
            with self.assertRaisesRegex(SBX.SandboxError, "conflicts with private home adapter"):
                SBX.linux_command(SBX.parse([], backend="Linux", home=self.home, cwd=collision))
            with self.assertRaisesRegex(SBX.SandboxError, "conflicts with private home adapter"):
                SBX.linux_command(self.plan("--ro", str(self.home / ".config")))
            self.assertIn("--bind", SBX.linux_command(SBX.parse(["--no-skills"], backend="Linux", home=self.home, cwd=collision)))

    def test_linux_skills_bound_ro_and_aliases(self):
        self.make_sources()
        with mock.patch.object(SBX.shutil, "which", return_value="/usr/bin/bwrap"):
            argv = SBX.linux_command(self.plan())
        sources = SBX.skill_bindings(self.plan().sources, self.home)
        for source, target in sources:
            self.assertIn(["--ro-bind", str(source), str(target)], [argv[i:i+3] for i in range(len(argv)-2)])
        self.assertIn(["--symlink", "../.agents/skills", str(self.home / ".claude/skills")],
                      [argv[i:i+3] for i in range(len(argv)-2)])

    def test_mac_denies_default_and_limits_keychain_ipc(self):
        profile = SBX.macos_profile(self.plan(backend="Darwin"), self.root)
        self.assertIn("(deny default)", profile)
        self.assertIn(SBX.sbpl_path(self.project), profile)
        self.assertNotIn('com.apple.SecurityServer', profile)
        self.assertNotIn('com.apple.securityd.xpc', profile)
        self.assertNotIn('appleevent-send', profile)
        self.assertNotIn('lsopen', profile)
        self.assertNotIn('global-name-prefix', profile)
        self.assertIn('(allow network*)', profile)
        self.assertIn('com.apple.SystemConfiguration.configd', profile)
        self.assertIn('com.apple.SystemConfiguration.DNSConfiguration', profile)
        self.assertIn(SBX.sbpl_path(Path("/var"), "literal"), profile)
        offline = SBX.macos_profile(self.plan("--offline", backend="Darwin"), self.root)
        self.assertNotIn("(allow network*)", offline)
        self.assertNotIn('com.apple.SystemConfiguration.configd', offline)
        self.assertNotIn('com.apple.SystemConfiguration.DNSConfiguration', offline)

    def test_mac_writes_only_grants_and_scratch(self):
        profile = SBX.macos_profile(self.plan("--ro", str(self.ro), "--rw", str(self.rw), backend="Darwin"), self.root)
        writable = [line for line in profile.splitlines() if line.startswith("(allow file-write*")]
        self.assertTrue(any(SBX.sbpl_path(self.project) in line and SBX.sbpl_path(self.rw) in line for line in writable))
        self.assertFalse(any(SBX.sbpl_path(self.ro) in line for line in writable))

    def test_mac_symlinks_outside_are_not_whitelisted(self):
        private = self.root / "private"
        private.mkdir()
        (self.project / "outside").symlink_to(private, target_is_directory=True)
        profile = SBX.macos_profile(self.plan(backend="Darwin"), self.root / "scratch")
        self.assertIn(SBX.sbpl_path(self.project), profile)
        self.assertNotIn(SBX.sbpl_path(private), profile)

    def test_mac_escapes_paths_as_literals_not_regex(self):
        funky = self.root / 'my [odd] "name"'
        funky.mkdir()
        profile = SBX.macos_profile(self.plan("--ro", str(funky), backend="Darwin"), self.root)
        self.assertIn(SBX.sbpl_path(funky), profile)
        self.assertNotIn(f'(regex "{funky}")', profile)

    def test_mac_allows_pty_ioctl_and_developer_dir_read(self):
        self.assertIn("/var/select/developer_dir", SBX.MAC_READ_FILES)
        self.assertIn("/private/var/select/developer_dir", SBX.MAC_READ_FILES)
        profile = SBX.macos_profile(self.plan(backend="Darwin"), self.root)
        ioctl = [line for line in profile.splitlines() if line.startswith("(allow file-ioctl")]
        self.assertTrue(any('^/dev/ttys[0-9]+$' in line for line in ioctl))

    def test_mac_git_protection(self):
        git = self.project / ".git"
        git.mkdir()
        profile = SBX.macos_profile(self.plan(backend="Darwin"), self.root)
        # A blanket file-write* deny does not subtract from the parent
        # project's allow on macOS 27 (verified live); granular denies do.
        self.assertNotIn(f"(deny file-write* {SBX.sbpl_path(git)})", profile)
        for operation in ("file-write-data", "file-write-create", "file-write-unlink"):
            self.assertIn(f"(deny {operation} {SBX.sbpl_path(git)})", profile)

    def test_private_home_symlinks_reach_tracked_sources(self):
        self.make_sources()
        with tempfile.TemporaryDirectory(prefix="sbx-home-test-") as name:
            scratch = Path(name)
            SBX.prepare_private_home(self.plan(backend="Darwin"), scratch)
            home = scratch / "home"
            self.assertEqual((home / ".claude/skills/review/SKILL.md").read_text(), "skill")
            self.assertEqual((home / ".config/muse/AGENTS.md").read_text(), "instructions")
            self.assertEqual((home / ".claude/agents/worker.md").read_text(), "worker")
            self.assertEqual((home / ".agents/instructions/owned-tools.md").read_text(), "procedure")

    def test_installed_contracts_reach_every_referenced_instruction(self):
        (self.home / "usr").symlink_to(SCRIPT.resolve().parents[4])
        with tempfile.TemporaryDirectory(prefix="sbx-home-test-") as name:
            scratch = Path(name)
            SBX.prepare_private_home(self.plan(backend="Darwin"), scratch)
            home = scratch / "home"
            contracts = [home / ".codex/AGENTS.md", home / ".agents/instructions/AGENTS.md", home / ".agents/instructions/lean.md"]
            references = {match for contract in contracts
                          for match in re.findall(r"~/(\.agents/instructions/[\w.-]+\.md)", contract.read_text())}
            self.assertIn(".agents/instructions/owned-tools.md", references)
            for reference in sorted(references):
                with self.subTest(reference=reference):
                    self.assertTrue((home / reference).is_file())

    def test_explain_does_not_execute(self):
        plan = self.plan("--explain", "--", "echo", "hello")
        with mock.patch.object(SBX, "parse", return_value=plan), \
             mock.patch.object(SBX.shutil, "which", return_value="/usr/bin/bwrap"), \
             mock.patch.object(SBX.subprocess, "call") as call, redirect_stdout(io.StringIO()) as out:
            self.assertEqual(SBX.main(["--explain"]), 0)
        self.assertIn("project (rw):", out.getvalue())
        self.assertIn("network: unrestricted", out.getvalue())
        call.assert_not_called()


class LiveTests(LocalFixture):
    def run_sandbox(self, *args):
        return subprocess.run([sys.executable, str(SCRIPT), *args], cwd=self.project,
                              text=True, capture_output=True, check=False)

    def interpreter(self):
        for candidate in ("/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"):
            if Path(candidate).is_file():
                return candidate
        self.skipTest("no python3 interpreter in a system runtime path")

    def test_live_read_write_and_symlink(self):
        (self.project / "ok").write_text("open", encoding="utf-8")
        (self.ro / "readable").write_text("read", encoding="utf-8")
        secret = self.root / "private"
        secret.write_text("secret", encoding="utf-8")
        (self.project / "escape").symlink_to(secret)
        code = (
            "from pathlib import Path; "
            "p=Path.cwd(); "
            "assert (p/'ok').read_text()=='open'; "
            "(p/'write').write_text('allowed'); "
            f"assert Path({str(self.ro)!r}, 'readable').read_text()=='read'; "
            f"assert not Path({str(secret)!r}).exists(); "
            "assert not (p/'escape').exists(); "
            f"assert not Path({str(self.ro)!r}, 'no').write_text('x')"
        )
        # The final expression is expected to raise an OS error on a read-only mount.
        result = self.run_sandbox("--ro", str(self.ro), "--offline", "--", self.interpreter(), "-c", code)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.project / "write").read_text(), "allowed")
        self.assertFalse((self.ro / "no").exists())
        self.assertEqual(secret.read_text(), "secret")

    def test_live_private_path_and_offline_network(self):
        secret = self.root / "host-secret"
        secret.write_text("private", encoding="utf-8")
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen()
            port = listener.getsockname()[1]
            code = (
                "import pathlib,socket\n"
                f"assert not pathlib.Path({str(secret)!r}).exists()\n"
                "s=socket.socket(); s.settimeout(0.5)\n"
                f"try: s.connect(('127.0.0.1', {port}))\n"
                "except OSError: print('blocked')\n"
                "else: raise SystemExit('connected')"
            )
            online = self.run_sandbox("--", self.interpreter(), "-c", code)
            offline = self.run_sandbox("--offline", "--", self.interpreter(), "-c", code)
        self.assertNotEqual(online.returncode, 0, online.stdout + online.stderr)
        self.assertEqual(offline.returncode, 0, offline.stdout + offline.stderr)
        self.assertEqual(offline.stdout.strip(), "blocked")

    def test_live_online_resolves_localhost(self):
        code = (
            "import socket\n"
            "assert socket.gethostbyname('localhost') == '127.0.0.1', socket.gethostbyname('localhost')\n"
            "print('resolved')"
        )
        result = self.run_sandbox("--", self.interpreter(), "-c", code)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.strip(), "resolved")

    def test_live_mac_pty_ioctl(self):
        if sys.platform != "darwin":
            self.skipTest("pty ioctl profile is macOS-only")
        import pty
        controller, replica = pty.openpty()
        try:
            result = subprocess.run(
                [sys.executable, str(SCRIPT), "--offline", "--",
                 self.interpreter(), "-c", "import termios; termios.tcgetattr(0)"],
                stdin=replica, capture_output=True, text=True, cwd=self.project, timeout=60)
        finally:
            import os as _os
            _os.close(controller)
            _os.close(replica)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_live_mac_developer_dir_readable(self):
        if sys.platform != "darwin":
            self.skipTest("xcode-select is macOS-only")
        host = subprocess.run(["xcode-select", "-p"], capture_output=True, text=True, check=False)
        if host.returncode != 0:
            self.skipTest("no active developer directory on this host")
        result = self.run_sandbox("--offline", "--", "xcode-select", "-p")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.strip(), host.stdout.strip())

    def test_live_git_metadata_write_denied(self):
        git = self.project / ".git"
        git.mkdir()
        (git / "config").write_text("original", encoding="utf-8")
        code = (
            "from pathlib import Path\n"
            "for target in ('.git/config', '.git/new'):\n"
            "    try: Path(target).write_text('changed')\n"
            "    except OSError: pass\n"
            "    else: raise SystemExit('wrote ' + target)"
        )
        result = self.run_sandbox("--", self.interpreter(), "-c", code)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((git / "config").read_text(encoding="utf-8"), "original")
        self.assertFalse((git / "new").exists())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--live", action="store_true", help="run the host-kernel integration tests")
    args = parser.parse_args()
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(PolicyTests)
    suite.addTests(unittest.defaultTestLoader.loadTestsFromTestCase(OwnedHelpTests))
    if args.live:
        suite.addTests(unittest.defaultTestLoader.loadTestsFromTestCase(LiveTests))
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    return not result.wasSuccessful()


class OwnedHelpTests(unittest.TestCase):
    def test_help_examples(self):
        import re
        import shlex
        import subprocess
        import sys
        from pathlib import Path
        root = Path(__file__).resolve().parents[1]
        tool = root / "dotfiles/base/.local/bin/sbx"
        results = [subprocess.run([sys.executable, "-I", str(tool), *args], capture_output=True, text=True)
                   for args in (("-h",), ("--help",))]
        for result in results:
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, results[0].stdout)
        help_text = results[0].stdout
        examples = re.findall(r"^  sbx (.+)$", help_text, re.MULTILINE)
        self.assertIn("Examples:\n", help_text)
        self.assertTrue(examples)
        for example in examples:
            for word in shlex.split(example):
                if word.startswith("--") and word != "--":
                    self.assertIn(word, help_text.split("Examples:")[0])


    def test_primary_help_footer(self):
        import subprocess
        from pathlib import Path
        root = Path(__file__).resolve().parents[1]
        result = subprocess.run([str(root / "dotfiles/base/.local/bin/sbx"), "--help"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(result.stdout.rstrip().endswith("Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"), result.stdout)


if __name__ == "__main__":
    sys.exit(main())
