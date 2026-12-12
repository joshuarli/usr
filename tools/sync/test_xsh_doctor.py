"""`sync doctor` through the XSH executor, compared line for line with `dotfiles/doctor` on the same disposable home, with Python unavailable to the XSH run."""

import json
import os
import re
import shutil
import subprocess
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import xsh_prepared
from test_integration import SOURCE, XSH, XshHomeFixture

SHELL_NOISE = re.compile(r"^sh: .*/\.config/sh/config\.sh not readable, continuing without shared environment$")
DOCTOR = SOURCE.parents[1] / "dotfiles/doctor"
FEATURES = ("pi-subagent-bridge", "devin-free")
BRIDGE_TABLE = "[mcp_servers.pi-subagent-bridge]\ncommand = 'x'\n"
MAIL_TABLE = "[mcp_servers.agent-mail]\ncommand = 'agent-mail'\n"
FAKE_SYNC = """#!/bin/sh
case ${1:-} in
    plan) [ -z "${FAKE_PLAN:-}" ] || { cat "$FAKE_PLAN"; exit "${FAKE_PLAN_STATUS:-0}"; } ;;
    list) [ -z "${FAKE_LIST_STATUS:-}" ] || { echo "list refused" >&2; exit "$FAKE_LIST_STATUS"; } ;;
    launchers) [ -z "${FAKE_LAUNCHERS:-}" ] || { cat "$FAKE_LAUNCHERS"; echo "launchers complained" >&2; exit "${FAKE_LAUNCHERS_STATUS:-0}"; } ;;
esac
exec sh "$(dirname -- "$0")/sync.real" "$@"
"""


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshDoctorTests(XshHomeFixture):
    """Each case runs the shell doctor with Python and `sync doctor` with Python replaced by a stub that fails, from one home."""

    def setUp(self):
        super().setUp()
        (self.root / "sync").rename(self.root / "sync.real")
        self._script("sync", FAKE_SYNC)
        self._script("dotfiles/doctor", DOCTOR.read_text())
        (self.root / "python-stub").mkdir()
        self._script("python-stub/python3", "#!/bin/sh\necho python-attempted >&2\nexit 99\n")
        self.xsh_env["PATH"] = str(self.root / "python-stub") + os.pathsep + self.xsh_env["PATH"]
        subprocess.run(["git", "init", "-q", str(self.root)], env=self.env, check=True)
        self.switch(pi_subagent_bridge=False)

    def only(self, **changes: bool) -> None:
        """Every switch on except the bridge, then `changes`."""
        names = json.loads((self.root / "harnesses.json").read_text())
        self.switch(**(dict.fromkeys((name.replace("-", "_") for name in names), True) | {"pi_subagent_bridge": False} | changes))

    def environment(self, **variables: str) -> None:
        self.env.update(variables)
        self.xsh_env.update(variables)

    def stub(self, *names: str) -> None:
        (self.root / "home/.local/bin").mkdir(parents=True, exist_ok=True)
        for name in names:
            self._script(f"home/.local/bin/{name}", "#!/bin/sh\nexit 0\n")

    def launchers(self) -> list[str]:
        tools = subprocess.run(["sh", str(self.root / "sync"), "list"], env=self.env, text=True, capture_output=True, check=True).stdout.split()
        lines = subprocess.run(["sh", str(self.root / "sync"), "launchers", *tools], env=self.env, text=True, capture_output=True, check=True).stdout
        return [name for line in lines.splitlines() for name in line.split()[1:]]

    def healthy(self) -> None:
        self.switch(pi_subagent_bridge=False, codex=False, claude=False, opencode=False, pi=False)
        self._script("bin/brew", "#!/bin/sh\nexit 0\n")
        self._script("bin/readlink", '#!/bin/sh\n[ "$1" != /private/var/select/sh ] || { echo /bin/dash; exit 0; }\nexec /usr/bin/readlink "$@"\n')
        self.stub(*self.launchers())

    def policy(self, **status: str) -> None:
        names = [name for name in json.loads((self.root / "harnesses.json").read_text()) if name not in FEATURES]
        capabilities = []
        for ident, label, marks in (("resume", "resume", status), ("fork", "fork", {})):
            full = dict.fromkeys(names, "manual") | marks
            evidence = {name: "check" for name, value in full.items() if value == "verified"}
            capabilities.append({"id": ident, "label": label, "status": full, "evidence": evidence})
        self.write("tools/policy/policy.generated.json", json.dumps({"capabilities": capabilities}))

    def write(self, relative: str, text: str) -> Path:
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def oracle(self) -> subprocess.CompletedProcess[str]:
        xsh_prepared.verify(self.env, self.root)
        return subprocess.run(["sh", str(self.root / "dotfiles/doctor")], env=self.env, cwd=self.root, text=True, capture_output=True, timeout=120)

    def xsh_doctor(self, *flags: str) -> subprocess.CompletedProcess[str]:
        xsh_prepared.verify(self.xsh_env, self.root)
        result = subprocess.run(["sh", str(self.root / "sync"), "doctor", *flags], env=self.xsh_env, cwd=self.root, text=True,
                                capture_output=True, timeout=120)
        self.assertNotIn("python-attempted", result.stdout + result.stderr)
        return result

    def compare(self, quiet: bool = False) -> subprocess.CompletedProcess[str]:
        """The doctor part of `sync doctor` must equal the shell doctor's stdout and stderr, and fail exactly when it fails."""
        python = self.oracle()
        xsh = self.xsh_doctor()
        lines = self.lines(xsh.stdout)
        self.assertIn("links:", lines, xsh.stdout)
        self.assertEqual(lines[lines.index("links:"):], self.lines(python.stdout))
        self.assertEqual(self.errors(xsh), self.errors(python))
        self.assertEqual("ok: doctor passed" in lines, python.returncode == 0)
        if python.returncode:
            self.assertEqual(xsh.returncode, 1)
        if quiet:
            self.assert_quiet_tail(python)
        return python

    def lines(self, text: str) -> list[str]:
        return [line for line in text.splitlines() if not SHELL_NOISE.match(line)]

    def errors(self, result: subprocess.CompletedProcess[str]) -> list[str]:
        """The stderr lines, without the notice some hosts' `sh` prints on every start."""
        return self.lines(result.stderr)

    def assert_quiet_tail(self, python: subprocess.CompletedProcess[str]) -> None:
        quiet = self.xsh_doctor("--json")
        self.assertNotIn("links:", quiet.stdout)
        text = ("\n".join(self.errors(python)).strip() or "\n".join(self.lines(python.stdout)).strip()) if python.returncode else ""
        tail = [line[:200] for line in text.splitlines()[-20:]]
        self.assertEqual(self.errors(quiet), tail)

    def test_a_healthy_home_passes_with_a_silent_quiet_run(self):
        self.healthy()
        python = self.compare(quiet=True)
        self.assertEqual(python.returncode, 0, python.stdout + python.stderr)
        self.assertIn("ok: doctor passed", python.stdout)
        self.assertEqual(self.errors(self.xsh_doctor("--json")), [])

    def test_a_default_home_reports_missing_launchers_and_bridge_state(self):
        python = self.compare(quiet=True)
        self.assertIn("problem: ", python.stdout)
        self.assertRegex("\n".join(self.errors(python)), r"doctor: \d+ issue\(s\)")

    def test_link_plan_passing_and_conflicting(self):
        self.write("dotfiles/base/.bashrc", "bash")
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles"], env=self.env, check=True)
        self.healthy()
        (self.root / "home/.bashrc").write_text("mine")
        python = self.compare()
        self.assertIn("problem: sync plan failed (1)", python.stdout)
        (self.root / "home/.bashrc").unlink()
        self.sync_with("python", "links")
        python = self.compare(quiet=True)
        self.assertIn("ok: all declared layer links match", python.stdout)
        self.assertEqual(python.returncode, 0, python.stdout)

    def test_link_plan_line_counts_and_failed_plan_text(self):
        plans = {
            "links": ("LINK: a -> b\nLINK: c -> d\n  LINK: indented\nPRUNE: e\n", 0),
            "conflict": ("CONFLICT: x\nLINK: a -> b\n", 1),
            "failure": ("boom\nsecond line\n", 3),
            "silent failure": ("", 2),
            "conflict only": ("CONFLICT: x\n", 1),
            "prune failing": ("PRUNE: e\n", 4),
            "clean": ("nothing\n", 0),
        }
        self.healthy()
        for name, (text, status) in plans.items():
            with self.subTest(name):
                self.environment(FAKE_PLAN=str(self.write("fake-plan", text)), FAKE_PLAN_STATUS=str(status))
                python = self.compare()
                self.assertEqual("ok: all declared layer links match" in python.stdout, name == "clean")

    def test_owned_paths_missing_and_present(self):
        present = self.write("home/present file", "x")
        directory = self.root / "home/dir"
        directory.mkdir()
        runnable = self.write("home/runnable", "#!/bin/sh\n")
        runnable.chmod(0o755)
        plain = self.write("home/plain", "x")
        plain.chmod(0o644)
        (self.root / "home/dangling").symlink_to(self.root / "home/nowhere")
        records = [f"F\t{present}", f"F\t{self.root}/home/absent", f"F\t{self.root}/home/dangling", f"D\t{directory}", f"D\t{present}",
                   f"D\t{self.root}/home/absent-dir", f"K\t{runnable}", f"K\t{plain}", f"K\t{self.root}/home/absent-tool", f"S\t{self.root}/home/x",
                   f"E\t{self.root}/home/y", f"Z\t{self.root}/home/z", f"F\t\t{self.root}/home/doubled", "F", "", f"\tF\t{self.root}/home/leading\t",
                   f"F\t{self.root}/home/with\ttab", "F\t"]
        owned = self.root / "home/.local/state/sync/dl-owned"
        for terminated in (True, False):
            with self.subTest(terminated=terminated):
                self.write("home/.local/state/sync/dl-owned", "\n".join(records + [f"F\t{self.root}/home/unterminated"]) + ("\n" if terminated else ""))
                python = self.compare(quiet=True)
                self.assertIn("problem: ", python.stdout)
                self.assertEqual("unterminated" in python.stdout, terminated)
        owned.write_text(f"F\t{present}\nD\t{directory}\n")
        self.assertIn("ok: recorded files and installations exist", self.compare().stdout)
        owned.unlink()
        self.assertIn("ok: no ownership record (fresh installation)", self.compare().stdout)
        self.environment(DL_OWNED_FILE=str(self.write("custom-owned", f"F\t{self.root}/home/custom-absent\n")))
        self.assertIn("custom-absent", self.compare().stdout)

    def test_default_tool_launchers_missing_partial_and_complete(self):
        names = self.launchers()
        self.assertTrue(names)
        python = self.compare()
        self.assertIn(f"~/.local/bin/{names[0]})", python.stdout)
        self.stub(*names[: len(names) // 2])
        self.compare()
        self.stub(*names)
        self.assertIn("ok: default tool launchers exist", self.compare().stdout)

    def test_unreadable_tool_list_and_launchers(self):
        self.healthy()
        self.environment(FAKE_LIST_STATUS="5")
        python = self.compare()
        self.assertIn("problem: could not read sync default tools", python.stdout)
        self.assertIn("list refused", python.stdout)
        self.environment(FAKE_LIST_STATUS="")
        for text, status in (("nodejs node npm\ncmd\n  spaced   one  two  \n\n", 1), ("tool a\nunterminated b", 0), ("", 1)):
            with self.subTest(text=text):
                self.environment(FAKE_LAUNCHERS=str(self.write("fake-launchers", text)), FAKE_LAUNCHERS_STATUS=str(status))
                python = self.compare()
                self.assertEqual("could not read sync tool launchers" in python.stdout, status != 0)
                self.assertIn("launchers complained", python.stderr)

    def test_bridge_switches_with_and_without_launchers(self):
        stubs = ("claude", "pi", "opencode")
        claude, pi, opencode = "MCP bridge configuration is stale", "Pi MCP bridge configuration is stale", "OpenCode MCP bridge"
        cases = {
            "bridge off": ({"pi_subagent_bridge": False}, (), ["ok: Claude bridge is disabled and unregistered", "ok: Pi bridge is disabled and unregistered",
                                                              "ok: OpenCode bridge is not registered"], []),
            "bridge off, pi off": ({"pi_subagent_bridge": False, "pi": False}, (), ["ok: Pi bridge is disabled and unregistered"], []),
            "bridge on without launchers": ({"pi_subagent_bridge": True}, (), [], ["Claude", "Pi bridge", "OpenCode"]),
            "bridge on with launchers": ({"pi_subagent_bridge": True}, stubs, ["problem: Claude " + claude, pi, "ok: OpenCode bridge is not registered"], []),
            "bridge on, pi off": ({"pi_subagent_bridge": True, "pi": False}, stubs, ["problem: Claude " + claude], ["Pi bridge", "Pi MCP"]),
            "bridge on, claude and opencode off": ({"pi_subagent_bridge": True, "claude": False, "opencode": False}, stubs, [pi], ["Claude", opencode]),
            "bridge on, only pi launcher": ({"pi_subagent_bridge": True}, ("pi",), [pi], ["Claude", "OpenCode"]),
        }
        for name, (switches, launchers, present, absent) in cases.items():
            with self.subTest(name):
                self.reset_home()
                self.only(**switches)
                self.stub(*launchers)
                python = self.compare()
                for text in present:
                    self.assertIn(text, python.stdout)
                for text in absent:
                    self.assertNotIn(text, python.stdout)

    def test_registered_bridge_is_configured_and_a_disabled_one_is_stale(self):
        self.only(pi_subagent_bridge=True, pi=False)
        self.stub("claude")
        self._script("bin/node", "#!/bin/sh\nexit 0\n")
        subprocess.run([sys.executable, "-I", str(self.root / "tools/sync/claude-worker.py"), "install", "--core"], env=self.env, check=True,
                       capture_output=True)
        python = self.compare(quiet=True)
        self.assertIn("ok: Claude bridge is configured", python.stdout)
        self.switch(pi_subagent_bridge=False)
        python = self.compare()
        self.assertIn("problem: Claude MCP bridge configuration is stale", python.stdout)
        self.assertIn("disabled pi-subagent-bridge MCP registration or ownership record is still present", python.stdout)

    def test_core_follows_the_pi_switch(self):
        self.switch(pi_subagent_bridge=True, pi=True, codex=False)
        self.stub("claude", "pi")
        python = self.compare()
        self.assertIn("Pi SDK worker dependency is not installed", python.stdout)
        self.switch(pi=False)
        python = self.compare()
        self.assertNotIn("Pi SDK worker dependency is not installed", python.stdout)
        self.assertIn("registration is missing, unowned, or outdated", python.stdout)

    def test_codex_configuration_tables(self):
        tables = {"none": "", "bridge": BRIDGE_TABLE, "mail": MAIL_TABLE, "both": BRIDGE_TABLE + MAIL_TABLE,
                  "wildcard": "[mcp_serversXpi-subagent-bridge]\n[mcp_servers_agent-mail]\n", "indented": "  [mcp_servers.pi-subagent-bridge]\n [mcp_servers.agent-mail]\n",
                  "no trailing newline": "[mcp_servers.agent-mail]", "other": "[mcp_servers.pi-subagent-bridge-two]\n"}
        for bridge in (True, False):
            for name, text in tables.items():
                with self.subTest(bridge=bridge, tables=name):
                    self.switch(pi_subagent_bridge=bridge, codex=True)
                    self.write("home/.codex/config.toml", text)
                    python = self.compare()
                    self.assertIn("Codex", python.stdout)
        self.switch(codex=False)
        self.assertNotIn("Codex", self.compare().stdout)
        self.switch(codex=True)
        (self.root / "home/.codex/config.toml").unlink()
        self.assertNotIn("Codex", self.compare().stdout)

    def test_mail_registered_and_unregistered(self):
        self.switch(pi=False, codex=False, command_code=False, claude=True)
        python = self.compare()
        self.assertIn("problem: agent-mail is unregistered or the old Intercom installation remains", python.stdout)
        self.sync_with("python", "bridge")
        python = self.compare()
        self.assertIn("ok: agent-mail is registered and Intercom is retired", python.stdout)
        self.write("home/.local/share/agent-intercom-claude/x", "old")
        self.compare()
        self.switch(claude=False, codex=False, opencode=False, pi=False)
        self.assertNotIn("agent-mail", self.compare().stdout)

    def test_opencode_bridge_registered_and_absent(self):
        self.switch(pi_subagent_bridge=True, pi=False, claude=False, codex=False)
        self.stub("opencode")
        self.assertIn("ok: OpenCode bridge is not registered", self.compare().stdout)
        config = {"mcp": {"servers": {"pi-subagent-bridge": {"type": "local", "command": ["pi-subagent-bridge", "mcp"]}}}}
        self.write("home/.config/opencode/opencode.json", json.dumps(config))
        python = self.compare(quiet=True)
        self.assertIn("problem: OpenCode MCP bridge is registered", python.stdout)
        self.write("home/.config/opencode/opencode.json", "{broken")
        python = self.compare()
        self.assertIn("problem: OpenCode MCP bridge is registered", python.stdout)
        (self.root / "home/.local/bin/opencode").unlink()
        self.assertNotIn("OpenCode", self.compare().stdout)
        self.switch(pi_subagent_bridge=False)
        self.assertIn("OpenCode MCP bridge is registered", self.compare().stdout)

    def test_capability_warnings_and_unreadable_inventories(self):
        self.healthy()
        self.switch(claude=True, codex=True)
        self.stub(*self.launchers())
        self.policy()
        self.assertIn("ok: enabled harness lifecycle capabilities are verified or documented", self.compare().stdout)
        self.policy(claude="unverified", codex="unverified", pi="unverified")
        python = self.compare(quiet=True)
        self.assertIn("warn: claude: unverified resume", python.stdout)
        self.assertIn("warn: codex: unverified resume", python.stdout)
        self.assertNotIn("warn: pi:", python.stdout)
        policies = {"no inventory": "{}", "not a list": '{"capabilities": {}}', "bad entry": '{"capabilities": [1]}',
                    "uncovered": '{"capabilities": [{"id": "a", "label": "b", "status": {"claude": "manual"}}]}'}
        for name, text in policies.items():
            with self.subTest(name):
                self.write("tools/policy/policy.generated.json", text)
                python = self.compare()
                self.assertIn("warn: capability inventory could not be read", python.stdout)
                self.assertIn("capabilities: ", python.stdout)
                self.assertNotIn("problem: ", "".join(line for line in python.stdout.splitlines() if "capab" in line))
        self.write("tools/policy/policy.generated.json", "{}")
        (self.root / "tools/sync/capabilities.py").unlink()
        self.assertNotIn("capabilit", self.compare().stdout)

    def test_agent_instructions_and_skills_present_and_absent(self):
        self.healthy()
        self.write("dotfiles/base/.agents/instructions/AGENTS.md", "rules")
        self.write("dotfiles/base/.agents/skills/skill/SKILL.md", "skill")
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles"], env=self.env, check=True)
        python = self.compare(quiet=True)
        self.assertIn("problem: canonical agent instructions are unavailable at ~/.agents/instructions/AGENTS.md", python.stdout)
        self.assertIn("problem: shared agent skills are unavailable at ~/.agents/skills", python.stdout)
        self.sync_with("python", "links")
        python = self.compare(quiet=True)
        self.assertEqual(python.returncode, 0, python.stdout)
        self.assertIn("ok: canonical agent instructions are available or not declared", python.stdout)
        source = self.root / "dotfiles/base/.agents/instructions/AGENTS.md"
        source.chmod(0)
        self.assertIn("problem: canonical agent instructions are unavailable", self.compare().stdout)
        source.chmod(0o644)
        shutil.rmtree(self.root / "home/.agents/skills")
        self.assertIn("problem: shared agent skills are unavailable", self.compare().stdout)
        (self.root / "dotfiles/base/.agents/instructions").rename(self.root / "dotfiles/base/.agents/moved")
        self.assertIn("ok: canonical agent instructions are available or not declared", self.compare().stdout)

    def test_symlinked_configuration_skills_and_owned_directories_are_followed(self):
        """A linked home reaches these through symlinks, which the shell's -f and -d follow."""
        self.healthy()
        self.switch(codex=True)
        self.write("dotfiles/base/.agents/skills/skill/SKILL.md", "skill")
        (self.root / "home/.agents").mkdir(parents=True, exist_ok=True)
        (self.root / "home/.agents/skills").symlink_to(self.root / "dotfiles/base/.agents/skills")
        (self.root / "home/.codex").mkdir(parents=True, exist_ok=True)
        (self.root / "home/.codex/config.toml").symlink_to(self.write("codex-config.toml", MAIL_TABLE))
        linked = self.root / "home/linked-dir"
        linked.symlink_to(self.root / "dotfiles")
        self.write("home/.local/state/sync/dl-owned", f"D\t{linked}\n")
        python = self.compare()
        self.assertIn("ok: shared agent skills are available or not declared", python.stdout)
        self.assertIn("ok: Codex agent-mail MCP server is configured", python.stdout)
        self.assertIn("ok: recorded files and installations exist", python.stdout)

    def test_homebrew_and_the_posix_shell_selection(self):
        self.healthy()
        self._script("bin/brew", "#!/bin/sh\necho \"bundle check: $*\"\necho 'missing: wget' >&2\nexit 1\n")
        python = self.compare(quiet=True)
        if sys.platform == "darwin":
            self.assertIn("problem: Brewfile packages missing or check failed", python.stdout)
            self.assertIn("missing: wget", python.stdout)
        self._script("bin/brew", '#!/bin/sh\n[ "$HOMEBREW_NO_AUTO_UPDATE$HOMEBREW_NO_ANALYTICS" = 11 ] || exit 7\n[ "$1 $2" = "bundle check" ] || exit 8\nexit 0\n')
        self.compare()
        (self.root / "bin/brew").unlink()
        self.compare()
        self._script("bin/readlink", "#!/bin/sh\necho /bin/bash\n")
        python = self.compare()
        if sys.platform == "darwin":
            self.assertIn("problem: /bin/sh runs /bin/bash, not dash; run: sh host/macos/setup-macos posix-sh", python.stdout)
        self._script("bin/readlink", "#!/bin/sh\nexit 1\n")
        self.compare()

    @unittest.skipUnless(sys.platform == "linux", "doctor checks Alpine DNS only on Linux")
    def test_alpine_dns_reads_the_host_root_not_the_real_etc(self):
        self.healthy()
        self.assertNotIn("Alpine DNS:", self.compare(quiet=True).stdout)
        self.write("host-root/etc/os-release", "ID=alpine\n")
        self.assertIn("problem: Unbound configuration or validator is missing", self.compare(quiet=True).stdout)
        config = self.write("host-root/etc/unbound/unbound.conf", "server:\n")
        validator = self.write("host-root/usr/sbin/unbound-checkconf", f'#!/bin/sh\n[ "$1" = "{config}" ] || exit 9\necho "$1: checked"\nexit "${{FAKE_UNBOUND:-0}}"\n')
        validator.chmod(0o755)
        self.assertIn("ok: Unbound configuration parses", self.compare(quiet=True).stdout)
        self.environment(FAKE_UNBOUND="1")
        python = self.compare(quiet=True)
        self.assertIn("problem: Unbound configuration fails validation", python.stdout)
        self.assertIn(f"{config}: checked", python.stdout)


if __name__ == "__main__":
    unittest.main()
