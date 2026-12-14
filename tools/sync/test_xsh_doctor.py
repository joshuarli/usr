"""`sync doctor` through the XSH executor, checked against fixtures on a disposable home, with Python unavailable to the XSH run."""

import json
import os
import re
import shutil
import subprocess
import sys
import unittest
from pathlib import Path
from typing import TypedDict, override

sys.path.insert(0, str(Path(__file__).resolve().parent))
import xsh_prepared
from test_integration import SOURCE, XSH, XSH_BUILDLIB, XshHomeFixture

SHELL_NOISE = re.compile(r"^sh: .*/\.config/sh/config\.sh not readable, continuing without shared environment$")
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


class Observation(TypedDict):
    stdout: list[str]
    stderr: list[str]
    passed: bool
    quiet_stderr: list[str] | None


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshDoctorTests(XshHomeFixture):
    """Replay doctor observations with a Python stub that fails if invoked."""

    @override
    def setUp(self) -> None:
        super().setUp()
        self.fixture = xsh_prepared.Fixture(self, self.root)
        (self.root / "sync").rename(self.root / "sync.real")
        self._script("sync", FAKE_SYNC)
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
        tools = self.sync_with("xsh", "list").stdout.split()
        lines = self.sync_with("xsh", "launchers", *tools).stdout
        return [name for line in lines.splitlines() for name in line.split()[1:]]

    def install_claude_core(self) -> None:
        command = [XSH, str(SOURCE / "test_bridges_driver.xsh"), "--", "claude", "install", "--core"]
        env = dict(self.xsh_env, XSH_MODULE_PATH=f"{XSH_BUILDLIB}:{SOURCE}", BRIDGE_ROOT=str(self.root))
        xsh_prepared.verify(env, self.root)
        subprocess.run(command, env=env, cwd=self.root, check=True, capture_output=True, timeout=120)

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

    def xsh_doctor(self, *flags: str) -> subprocess.CompletedProcess[str]:
        xsh_prepared.verify(self.xsh_env, self.root)
        result = subprocess.run(["sh", str(self.root / "sync"), "doctor", *flags], env=self.xsh_env, cwd=self.root, text=True,
                                capture_output=True, timeout=120)
        self.assertNotIn("python-attempted", result.stdout + result.stderr)
        return result

    def observe(self, quiet: bool) -> Observation:
        xsh = self.xsh_doctor()
        lines = self.lines(xsh.stdout)
        self.assertIn("links:", lines, xsh.stdout)
        lines = lines[lines.index("links:"):]
        errors, passed = self.errors(xsh), "ok: doctor passed" in lines
        if not passed:
            self.assertEqual(xsh.returncode, 1)
        quiet_errors = self.quiet_errors() if quiet else None
        return Observation(stdout=lines, stderr=errors, passed=passed, quiet_stderr=quiet_errors)

    def compare(self, quiet: bool = False) -> subprocess.CompletedProcess[str]:
        observation = self.observe(quiet)
        self.fixture.check(observation)
        return subprocess.CompletedProcess([], 0 if observation["passed"] else 1,
                                           "".join(line + "\n" for line in observation["stdout"]),
                                           "".join(line + "\n" for line in observation["stderr"]))

    def lines(self, text: str) -> list[str]:
        plan_heading = f"sync plan  {os.uname().nodename.split('.', 1)[0]}"
        return ["sync plan  <HOST>" if line == plan_heading else line
                for line in text.splitlines() if not SHELL_NOISE.match(line)]

    def errors(self, result: subprocess.CompletedProcess[str]) -> list[str]:
        """The stderr lines, without the notice some hosts' `sh` prints on every start."""
        return self.lines(result.stderr)

    def quiet_errors(self) -> list[str]:
        quiet = self.xsh_doctor("--json")
        self.assertNotIn("links:", quiet.stdout)
        return self.errors(quiet)

    def test_a_healthy_home_passes_with_a_silent_quiet_run(self):
        self.healthy()
        doctor = self.compare(quiet=True)
        self.assertEqual(doctor.returncode, 0, doctor.stdout + doctor.stderr)
        self.assertIn("ok: doctor passed", doctor.stdout)

    @unittest.skipIf(xsh_prepared.updating(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self) -> None:
        self.healthy()
        observation = self.observe(quiet=True)
        source = self.fixture.reference(f"{type(self).__name__}.test_a_healthy_home_passes_with_a_silent_quiet_run.json")
        recorded = source.read_text()
        corrupted = recorded.replace('"quiet_stderr": []', '"quiet_stderr": ["unexpected diagnostic"]', 1)
        self.assertNotEqual(recorded, corrupted)
        directory = self.root / "corrupted"
        directory.mkdir()
        path = directory / self.fixture.path.name
        path.write_text(recorded)
        xsh_prepared.Fixture(self, self.root, directory).check(observation)
        path.write_text(corrupted)
        with self.assertRaisesRegex(self.failureException, "observation 1 of"):
            xsh_prepared.Fixture(self, self.root, directory).check(observation)

    def test_a_default_home_reports_missing_launchers_and_bridge_state(self):
        doctor = self.compare(quiet=True)
        self.assertIn("problem: ", doctor.stdout)
        self.assertRegex("\n".join(self.errors(doctor)), r"doctor: \d+ issue\(s\)")

    def test_link_plan_passing_and_conflicting(self):
        self.write("dotfiles/base/.bashrc", "bash")
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles"], env=self.env, check=True)
        self.healthy()
        (self.root / "home/.bashrc").write_text("mine")
        doctor = self.compare()
        self.assertIn("problem: sync plan failed (1)", doctor.stdout)
        (self.root / "home/.bashrc").unlink()
        self.sync_with("xsh", "links")
        doctor = self.compare(quiet=True)
        self.assertIn("ok: all declared layer links match", doctor.stdout)
        self.assertEqual(doctor.returncode, 0, doctor.stdout)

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
                doctor = self.compare()
                self.assertEqual("ok: all declared layer links match" in doctor.stdout, name == "clean")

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
                doctor = self.compare(quiet=True)
                self.assertIn("problem: ", doctor.stdout)
                self.assertEqual("unterminated" in doctor.stdout, terminated)
        owned.write_text(f"F\t{present}\nD\t{directory}\n")
        self.assertIn("ok: recorded files and installations exist", self.compare().stdout)
        owned.unlink()
        self.assertIn("ok: no ownership record (fresh installation)", self.compare().stdout)
        self.environment(DL_OWNED_FILE=str(self.write("custom-owned", f"F\t{self.root}/home/custom-absent\n")))
        self.assertIn("custom-absent", self.compare().stdout)

    def test_uninstall_blockers_are_counted_and_listed(self):
        self.healthy()
        home = self.root / "home"
        steady, changed, bare = (self.write(f"home/{name}", "x") for name in ("steady", "changed", "bare"))
        tree = home / "tree"
        tree.mkdir()
        (tree / "member").write_text("x")
        records = [("F", steady), ("F", changed), ("F", bare), ("D", tree)]
        self.write("home/.local/state/sync/dl-owned", "".join(f"{kind}\t{path}\n" for kind, path in records))
        proofs = {str(path): {"kind": kind, "fingerprint": xsh_prepared.fingerprint(path, kind)} for kind, path in records[:2]}
        self.write("home/.local/state/sync/dl-owned.verified.json", json.dumps({"schema": 1, "entries": proofs}))
        changed.write_text("modified after its proof")
        stdout = self.xsh_doctor().stdout
        self.assertIn("warn: uninstall would refuse 3 recorded paths (1 drifted, 2 unverified)", stdout)
        self.assertIn(f"drifted: {changed}", stdout)
        self.assertIn(f"unverified: {bare}", stdout)
        self.assertIn(f"unverified: {tree}", stdout)
        self.assertNotIn(f"drifted: {steady}", stdout)
        self.assertNotIn(f"unverified: {steady}", stdout)
        self.assertIn("sh sync prove records the missing proofs for the 2 unverified paths", stdout)
        self.assertIn("sh sync prove --drifted would also accept the 1 drifted paths listed above as sync's own whatever changed in them, "
                      "and uninstall would then delete them", stdout)
        self.sync_with("xsh", "prove", "--drifted")
        self.assertIn("ok: uninstall would remove every recorded path (0 drifted, 0 unverified)", self.xsh_doctor().stdout)

    def test_a_drifted_path_alone_does_not_offer_the_plain_prove(self):
        self.healthy()
        changed = self.write("home/changed", "x")
        self.write("home/.local/state/sync/dl-owned", f"F\t{changed}\n")
        proof = {str(changed): {"kind": "F", "fingerprint": xsh_prepared.fingerprint(changed, "F")}}
        self.write("home/.local/state/sync/dl-owned.verified.json", json.dumps({"schema": 1, "entries": proof}))
        changed.write_text("modified after its proof")
        stdout = self.xsh_doctor().stdout
        self.assertIn(f"drifted: {changed}", stdout)
        self.assertNotIn("sh sync prove records the missing proofs", stdout)
        self.assertIn("sh sync prove --drifted would also accept the 1 drifted paths", stdout)

    def test_unproven_install_intents_are_listed_apart_and_never_offered_to_prove(self):
        self.healthy()
        launched = self.write("home/launched", "x")
        self.write("home/.local/state/sync/dl-owned", f"F\t{launched}\n")
        self.write("home/.local/state/sync/dl-owned.verified.json",
                   json.dumps({"schema": 1, "entries": {str(launched): {"kind": "F", "fingerprint": ""}}}))
        stdout = self.xsh_doctor().stdout
        self.assertIn("warn: uninstall would leave 1 unproven install intents in place (0 drifted, 0 unverified)", stdout)
        self.assertIn(f"intent: {launched}", stdout)
        self.assertIn("run sh sync tools to finish the interrupted install", stdout)
        self.assertNotIn("sh sync prove", stdout)
        self.assertNotIn("uninstall would refuse", stdout)

    def test_doctor_reports_recorded_harness_versions_without_a_release_lookup(self):
        self.environment(DL_PROFILE="desktop")
        self.stub("codex", "opencode")
        opencode = {"aarch64-apple-darwin": "darwin-arm64", "x86_64-unknown-linux-musl": "linux-x64",
                    "aarch64-unknown-linux-musl": "linux-arm64"}[self.triple]
        for tool, target in (("codex", self.triple), ("opencode", opencode)):
            self.write(f"home/.local/state/dl/{tool}", f"{tool}-9.1.0-{target}\n")
        release = self.root / "tools/sync/sync_release.xsh"
        source = release.read_text()
        lookup = "export proc fetch_text(url: Str) -> Str {"
        seen = self.root / "release-lookup"
        self.assertIn(lookup, source)
        release.write_text(source.replace(lookup, lookup + f"\n  let _ = Path({json.dumps(str(seen))}).write(url)", 1))
        result = self.xsh_doctor("--json")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        tasks = {task["name"]: task["detail"] for task in json.loads(result.stdout)["tasks"]}
        for tool in ("codex", "opencode"):
            self.assertEqual(tasks[f"tool:{tool}"], "installed 9.1.0")
        self.assertFalse(seen.exists(), seen.read_text() if seen.exists() else "")

    def test_default_tool_launchers_missing_partial_and_complete(self):
        names = self.launchers()
        self.assertTrue(names)
        doctor = self.compare()
        self.assertIn(f"~/.local/bin/{names[0]})", doctor.stdout)
        self.stub(*names[: len(names) // 2])
        self.compare()
        self.stub(*names)
        self.assertIn("ok: default tool launchers exist", self.compare().stdout)

    def test_unreadable_tool_list_and_launchers(self):
        self.healthy()
        self.environment(FAKE_LIST_STATUS="5")
        doctor = self.compare()
        self.assertIn("problem: could not read sync default tools", doctor.stdout)
        self.assertIn("list refused", doctor.stdout)
        self.environment(FAKE_LIST_STATUS="")
        for text, status in (("nodejs node npm\ncmd\n  spaced   one  two  \n\n", 1), ("tool a\nunterminated b", 0), ("", 1)):
            with self.subTest(text=text):
                self.environment(FAKE_LAUNCHERS=str(self.write("fake-launchers", text)), FAKE_LAUNCHERS_STATUS=str(status))
                doctor = self.compare()
                self.assertEqual("could not read sync tool launchers" in doctor.stdout, status != 0)
                self.assertIn("launchers complained", doctor.stderr)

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
                doctor = self.compare()
                for text in present:
                    self.assertIn(text, doctor.stdout)
                for text in absent:
                    self.assertNotIn(text, doctor.stdout)

    def test_registered_bridge_is_configured_and_a_disabled_one_is_stale(self):
        self.only(pi_subagent_bridge=True, pi=False)
        self.stub("claude")
        self._script("bin/node", "#!/bin/sh\nexit 0\n")
        self.install_claude_core()
        doctor = self.compare(quiet=True)
        self.assertIn("ok: Claude bridge is configured", doctor.stdout)
        self.switch(pi_subagent_bridge=False)
        doctor = self.compare()
        self.assertIn("problem: Claude MCP bridge configuration is stale", doctor.stdout)
        self.assertIn("disabled pi-subagent-bridge MCP registration or ownership record is still present", doctor.stdout)

    def test_core_follows_the_pi_switch(self):
        self.switch(pi_subagent_bridge=True, pi=True, codex=False)
        self.stub("claude", "pi")
        doctor = self.compare()
        self.assertIn("Pi SDK worker dependency is not installed", doctor.stdout)
        self.switch(pi=False)
        doctor = self.compare()
        self.assertNotIn("Pi SDK worker dependency is not installed", doctor.stdout)
        self.assertIn("registration is missing, unowned, or outdated", doctor.stdout)

    def test_codex_configuration_tables(self):
        tables = {"none": "", "bridge": BRIDGE_TABLE, "mail": MAIL_TABLE, "both": BRIDGE_TABLE + MAIL_TABLE,
                  "wildcard": "[mcp_serversXpi-subagent-bridge]\n[mcp_servers_agent-mail]\n", "indented": "  [mcp_servers.pi-subagent-bridge]\n [mcp_servers.agent-mail]\n",
                  "no trailing newline": "[mcp_servers.agent-mail]", "other": "[mcp_servers.pi-subagent-bridge-two]\n"}
        for bridge in (True, False):
            for name, text in tables.items():
                with self.subTest(bridge=bridge, tables=name):
                    self.switch(pi_subagent_bridge=bridge, codex=True)
                    self.write("home/.codex/config.toml", text)
                    doctor = self.compare()
                    self.assertIn("Codex", doctor.stdout)
        self.switch(codex=False)
        self.assertNotIn("Codex", self.compare().stdout)
        self.switch(codex=True)
        (self.root / "home/.codex/config.toml").unlink()
        self.assertNotIn("Codex", self.compare().stdout)

    def test_codex_bridge_needs_its_launcher(self):
        self.only(pi_subagent_bridge=True, claude=False, opencode=False, pi=False)
        self.write("home/.codex/config.toml", BRIDGE_TABLE + MAIL_TABLE)
        absent = self.compare()
        self.assertEqual(absent.returncode, 1)
        self.assertIn("problem: Codex MCP bridge launcher pi-subagent-bridge is missing or not executable (~/.local/bin/pi-subagent-bridge)", absent.stdout)
        self.assertNotIn("ok: Codex bridge is configured", absent.stdout)
        self.stub("pi-subagent-bridge")
        present = self.compare()
        self.assertIn("ok: Codex bridge is configured", present.stdout)
        self.assertNotIn("Codex MCP bridge launcher", present.stdout)

    def test_mail_registered_and_unregistered(self):
        self.switch(pi=False, codex=False, command_code=False, claude=True)
        doctor = self.compare()
        self.assertIn("problem: agent-mail is unregistered or the old Intercom installation remains", doctor.stdout)
        self.sync_with("xsh", "bridge")
        doctor = self.compare()
        self.assertIn("ok: agent-mail is registered and Intercom is retired", doctor.stdout)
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
        doctor = self.compare(quiet=True)
        self.assertIn("problem: OpenCode MCP bridge is registered", doctor.stdout)
        self.write("home/.config/opencode/opencode.json", "{broken")
        doctor = self.compare()
        self.assertIn("problem: OpenCode MCP bridge is registered", doctor.stdout)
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
        doctor = self.compare(quiet=True)
        self.assertIn("warn: claude: unverified resume", doctor.stdout)
        self.assertIn("warn: codex: unverified resume", doctor.stdout)
        self.assertNotIn("warn: pi:", doctor.stdout)
        policies = {"no inventory": "{}", "not a list": '{"capabilities": {}}', "bad entry": '{"capabilities": [1]}',
                    "uncovered": '{"capabilities": [{"id": "a", "label": "b", "status": {"claude": "manual"}}]}'}
        for name, text in policies.items():
            with self.subTest(name):
                self.write("tools/policy/policy.generated.json", text)
                doctor = self.compare()
                self.assertIn("warn: capability inventory could not be read", doctor.stdout)
                self.assertIn("capabilities: ", doctor.stdout)
                self.assertNotIn("problem: ", "".join(line for line in doctor.stdout.splitlines() if "capab" in line))
        self.write("tools/policy/policy.generated.json", "{}")
        (self.root / "tools/policy/policy.generated.json").unlink()
        self.assertNotIn("capabilit", self.compare().stdout)

    def test_agent_instructions_and_skills_present_and_absent(self):
        self.healthy()
        self.write("dotfiles/base/.agents/instructions/AGENTS.md", "rules")
        self.write("dotfiles/base/.agents/skills/skill/SKILL.md", "skill")
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles"], env=self.env, check=True)
        doctor = self.compare(quiet=True)
        self.assertIn("problem: canonical agent instructions are unavailable at ~/.agents/instructions/AGENTS.md", doctor.stdout)
        self.assertIn("problem: shared agent skills are unavailable at ~/.agents/skills", doctor.stdout)
        self.sync_with("xsh", "links")
        doctor = self.compare(quiet=True)
        self.assertEqual(doctor.returncode, 0, doctor.stdout)
        self.assertIn("ok: canonical agent instructions are available or not declared", doctor.stdout)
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
        doctor = self.compare()
        self.assertIn("ok: shared agent skills are available or not declared", doctor.stdout)
        self.assertIn("ok: Codex agent-mail MCP server is configured", doctor.stdout)
        self.assertIn("ok: recorded files and installations exist", doctor.stdout)

    def test_homebrew_and_the_posix_shell_selection(self):
        self.healthy()
        self._script("bin/brew", "#!/bin/sh\necho \"bundle check: $*\"\necho 'missing: wget' >&2\nexit 1\n")
        doctor = self.compare(quiet=True)
        if sys.platform == "darwin":
            self.assertIn("problem: Brewfile packages missing or check failed", doctor.stdout)
            self.assertIn("missing: wget", doctor.stdout)
        self._script("bin/brew", '#!/bin/sh\n[ "$HOMEBREW_NO_AUTO_UPDATE$HOMEBREW_NO_ANALYTICS" = 11 ] || exit 7\n[ "$1 $2" = "bundle check" ] || exit 8\nexit 0\n')
        self.compare()
        (self.root / "bin/brew").unlink()
        self.compare()
        self._script("bin/readlink", "#!/bin/sh\necho /bin/bash\n")
        doctor = self.compare()
        if sys.platform == "darwin":
            self.assertIn("problem: /bin/sh runs /bin/bash, not dash; run: sh host/macos/setup-macos posix-sh", doctor.stdout)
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
        doctor = self.compare(quiet=True)
        self.assertIn("problem: Unbound configuration fails validation", doctor.stdout)
        self.assertIn(f"{config}: checked", doctor.stdout)


if __name__ == "__main__":
    unittest.main()
