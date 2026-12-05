"""Graph construction and scoped action selection without real installs."""
from pathlib import Path
import io
import json
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parent))
import main


class MainTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name).resolve()
        self.switches = main.read_switches()
        self.switches["pi-subagent-bridge"] = True
        (root / "harnesses.json").write_text(json.dumps(self.switches))
        self.ctx = main.Context(root, root / "home", "darwin", "desktop", {"HOME": str(root / "home")})
        self.ctx.home.mkdir()

    def test_plan_reports_a_locked_tool_that_is_not_the_locked_release(self):
        launcher = self.ctx.home / ".local/bin/jaq"
        launcher.parent.mkdir(parents=True)
        launcher.write_text("#!/bin/sh\nexit 0\n")
        launcher.chmod(0o755)
        probe = main.installed(self.ctx, "jaq")
        self.assertFalse(probe.current)
        self.assertIn("keeps the installed jaq; the locked", probe.detail)
        launcher.unlink()
        self.assertEqual(main.installed(self.ctx, "jaq").detail, "missing jaq")

    def test_plan_treats_an_absent_usr_hook_as_fine_and_a_binary_that_cannot_run_as_a_failure(self):
        env = {**self.ctx.env, "USR_HOOK_PIN": str(self.ctx.root / "absent.pin.json")}
        ctx = main.Context(self.ctx.root, self.ctx.home, "darwin", "desktop", env)
        probe = main.installed(ctx, "usr-hook")
        self.assertTrue(probe.current)
        self.assertIn("hooks run the Python reference", probe.detail)
        launcher = ctx.home / ".local/bin/usr-hook"
        launcher.parent.mkdir(parents=True, exist_ok=True)
        payload = main.Installer(ctx.home, env=env).usr_hook_payload("a" * 64)
        payload.mkdir(parents=True)
        binary = payload / "usr-hook"
        binary.write_text("#!/bin/sh\nexit 126\n")
        binary.chmod(0o755)
        launcher.symlink_to(binary)
        probe = main.installed(ctx, "usr-hook")
        self.assertFalse(probe.current)
        self.assertIn("installed usr-hook cannot run", probe.detail)
        binary.write_text("#!/nonexistent/interpreter\n")
        self.assertIn("installed usr-hook cannot run", main.installed(ctx, "usr-hook").detail)

    def test_launchers_lists_usr_hook_only_while_a_release_is_pinned(self):
        pin = self.ctx.root / "usr-hook.pin.json"
        with patch.dict("os.environ", {"HOME": str(self.ctx.home), "USR_HOOK_PIN": str(pin)}):
            for pinned, expected in ((False, "usr-hook\n"), (True, "usr-hook usr-hook\n")):
                if pinned:
                    pin.write_text(json.dumps({"schema": 1, "repository": "joshuarli/usr", "tag": "usr-hook-release-" + "a" * 40,
                                               "assets": {"aarch64-apple-darwin": {"name": "usr-hook-aarch64-apple-darwin.tar.xz",
                                                                                     "size": 1, "sha256": "b" * 64}}}))
                with patch("sys.stdout", new_callable=io.StringIO) as out:
                    self.assertEqual(main.main(["launchers", "usr-hook"]), 0)
                self.assertEqual(out.getvalue(), expected)

    def test_explicit_npm_tool_fetches_node_first_without_host_steps(self):
        dag = main.graph(self.ctx, ["cmd"], setup=False).select(["tool:cmd"])
        names = [task.name for task in dag.order()]
        self.assertEqual(names, ["tool:nodejs", "tool:cmd"])

    def test_pnpm_is_a_standalone_native_install(self):
        dag = main.graph(self.ctx, ["pnpm"], setup=False).select(["tool:pnpm"])
        self.assertEqual([task.name for task in dag.order()], ["tool:pnpm"])

    def test_agent_desktop_is_a_standalone_native_install(self):
        dag = main.graph(self.ctx, ["agent-desktop"], setup=False).select(["tool:agent-desktop"])
        self.assertEqual([task.name for task in dag.order()], ["tool:agent-desktop"])

    def test_agent_desktop_probe_requires_a_real_executable_sibling_helper(self):
        # Full helper ancestor checks need a trusted path; shared checkouts can
        # sit below a world-writable /workspace. /tmp has the sticky exception.
        trusted = tempfile.TemporaryDirectory(prefix="usr-agent-desktop-", dir="/tmp")
        self.addCleanup(trusted.cleanup)
        home = Path(trusted.name)
        self.ctx = main.Context(self.ctx.root, home, "darwin", "desktop", {"HOME": str(home)})
        bundle = self.ctx.home / ".local/share/agent-desktop-native/releases/v1/bin"
        bundle.mkdir(parents=True)
        binary = bundle / "agent-desktop"
        binary.write_text("#!/bin/sh\nexit 0\n")
        binary.chmod(0o755)
        launcher = self.ctx.home / ".local/bin/agent-desktop"
        launcher.parent.mkdir(parents=True)
        launcher.symlink_to(binary)
        probe = main.installed(self.ctx, "agent-desktop")
        self.assertFalse(probe.current)
        self.assertIn("helper", probe.detail)
        helper = bundle / "agent-desktop-macos-helper"
        helper.write_text("#!/bin/sh\nexit 0\n")
        helper.chmod(0o644)
        self.assertFalse(main.installed(self.ctx, "agent-desktop").current)
        helper.chmod(0o755)
        self.assertTrue(main.installed(self.ctx, "agent-desktop").current)
        helper.chmod(0o775)
        self.assertFalse(main.installed(self.ctx, "agent-desktop").current)
        helper.chmod(0o755)
        bundle.chmod(0o775)
        self.assertFalse(main.installed(self.ctx, "agent-desktop").current)
        bundle.chmod(0o755)
        helper.unlink()
        helper.symlink_to(binary)
        self.assertFalse(main.installed(self.ctx, "agent-desktop").current)
        helper.unlink()
        helper.hardlink_to(binary)
        self.assertFalse(main.installed(self.ctx, "agent-desktop").current)

    def test_desktop_permissions_warns_only_while_a_grant_is_missing(self):
        launcher = self.ctx.home / ".local/bin/agent-desktop"
        launcher.parent.mkdir(parents=True)

        def respond(grants: dict[str, dict[str, str]]) -> None:
            payload = json.dumps({"ok": True, "data": grants})
            launcher.write_text(f"#!/bin/sh\nprintf '%s\\n' '{payload}'\n")
            launcher.chmod(0o755)

        respond({"accessibility": {"state": "denied"}, "screen_recording": {"state": "granted"}})
        lines = main.desktop_warnings(self.ctx)
        self.assertEqual([(line.name, line.state) for line in lines], [("desktop:permissions", "warn")])
        self.assertIn("accessibility not granted", lines[0].detail)
        self.assertIn("agent-desktop permissions --guide", lines[0].detail)

        respond({"accessibility": {"state": "granted"}, "screen_recording": {"state": "denied"}})
        self.assertIn("screen recording not granted", main.desktop_warnings(self.ctx)[0].detail)

        respond({"accessibility": {"state": "granted"}, "screen_recording": {"state": "granted"}})
        self.assertEqual(main.desktop_warnings(self.ctx), [])

        launcher.write_text("#!/bin/sh\nexit 1\n")
        self.assertIn("cannot read permissions", main.desktop_warnings(self.ctx)[0].detail)

        self.assertEqual(main.desktop_warnings(main.Context(self.ctx.root, self.ctx.home, "linux", "desktop", self.ctx.env)), [])

    def test_dsh_requires_pnpm_and_node(self):
        dag = main.graph(self.ctx, ["dsh"], setup=False).select(["tool:dsh"])
        self.assertEqual([t.name for t in dag.order()], ["tool:nodejs", "tool:pnpm", "tool:dsh"])

    def test_player_requires_ffmpeg_runtime(self):
        dag = main.graph(self.ctx, ["player"], setup=False).select(["tool:player"])
        self.assertEqual([t.name for t in dag.order()], ["tool:ffmpeg", "tool:player"])

    def test_codex_has_no_tool_prerequisites(self):
        dag = main.graph(self.ctx, ["codex"], setup=False).select(["tool:codex"])
        self.assertEqual([t.name for t in dag.order()], ["tool:codex"])

    def test_bridge_registration_tasks_serialize_their_sdk_install(self):
        tasks = main.graph(self.ctx, [], setup=True).tasks
        for name in ("claude-mcp", "pi-mcp"):
            self.assertIn("pi-sdk-install", tasks[name].resources)
        self.assertNotIn("pi-sdk-install", tasks["opencode-mcp"].resources)

    def test_tool_tasks_have_disjoint_resources(self):
        tasks = main.graph(self.ctx, ["cmd", "pnpm", "fd"], setup=False).tasks
        resources = [tasks[name].resources for name in ("tool:cmd", "tool:pnpm", "tool:fd", "tool:nodejs")]
        self.assertTrue(all(resources))
        for index, first in enumerate(resources):
            for second in resources[index + 1:]:
                self.assertFalse(first & second)

    def test_python_update_does_not_require_jaq(self):
        dag = main.graph(self.ctx, ["python3"], setup=False).select(["tool:python3"])
        self.assertEqual([t.name for t in dag.order()], ["tool:python3"])

    def test_bridge_requires_only_offline_pi_and_node(self):
        dag = main.graph(self.ctx, [], setup=True).select(["claude-mcp"])
        names = {task.name for task in dag.order()}
        self.assertTrue({"links", "tool:nodejs", "tool:pi", "pi-extensions", "claude-mcp"} <= names)
        self.assertFalse({"tool:cmd", "tool:opencode", "tool:claude"} & names,
                         "bridge registration must not install npm-managed provider harnesses")

    def test_pi_bridge_requires_only_offline_pi_and_node(self):
        dag = main.graph(self.ctx, [], setup=True).select(["pi-mcp"])
        names = {task.name for task in dag.order()}
        self.assertTrue({"links", "tool:nodejs", "tool:pi", "pi-extensions", "pi-mcp"} <= names)
        self.assertFalse({"tool:cmd", "tool:opencode", "tool:claude"} & names,
                         "bridge registration must not install npm-managed provider harnesses")

    def test_opencode_task_only_enforces_bridge_absence(self):
        dag = main.graph(self.ctx, [], setup=True).select(["opencode-mcp"])
        names = {task.name for task in dag.order()}
        self.assertEqual(names, {"links", "opencode-mcp"})

    def test_disabled_pi_does_not_get_reinstalled_through_bridge_dependencies(self):
        self.switches["pi"] = False
        (self.ctx.root / "harnesses.json").write_text(json.dumps(self.switches))
        goals = main.default_goals(self.ctx)
        names = {task.name for task in main.graph(self.ctx, main.tool_list(self.ctx), setup=True).select(goals).order()}
        self.assertNotIn("tool:pi", names)
        self.assertFalse({"pi-auth", "pi-mcp", "pi-extensions"} & names)
        self.assertIn("claude-mcp", names)

    def test_claude_bridge_without_pi_registers_core_using_only_links_and_node(self):
        self.switches["pi"] = False
        (self.ctx.root / "harnesses.json").write_text(json.dumps(self.switches))
        dag = main.graph(self.ctx, [], setup=True).select(["claude-mcp"])
        self.assertEqual({task.name for task in dag.order()}, {"links", "tool:nodejs", "claude-mcp"})
        with patch.object(main, "command") as run:
            run.return_value.returncode = 0
            self.assertTrue(main.bridge_status(self.ctx).current)
            main.bridge_apply(self.ctx)
        self.assertEqual([call.args[4:] for call in run.call_args_list], [("check", "--core"), ("install", "--core")])

    def test_claude_bridge_requires_an_enabled_parent_and_leaf(self):
        self.switches.update({"pi": False, "codex": False, "command-code": False})
        (self.ctx.root / "harnesses.json").write_text(json.dumps(self.switches))
        self.assertNotIn("claude-mcp", main.bridge_goals(self.ctx))
        self.switches["command-code"] = True
        (self.ctx.root / "harnesses.json").write_text(json.dumps(self.switches))
        self.assertIn("claude-mcp", main.bridge_goals(self.ctx))
        self.switches["claude"] = False
        (self.ctx.root / "harnesses.json").write_text(json.dumps(self.switches))
        self.assertNotIn("claude-mcp", main.bridge_goals(self.ctx))

    def test_all_harnesses_disabled_keeps_unrelated_setup_and_bridge_cleanup(self):
        (self.ctx.root / "harnesses.json").write_text(json.dumps(dict.fromkeys(self.switches, False)))
        self.assertEqual(main.bridge_goals(self.ctx), ["claude-mcp", "pi-mcp", "opencode-mcp"])
        self.assertNotIn("tool:cmd", main.default_goals(self.ctx))
        self.assertFalse({"codex", "claude", "devin", "opencode", "pi", "cmd"} & set(main.tool_list(self.ctx)))

    def test_disabled_bridge_cleans_registrations_without_installing_runtime(self):
        native_tools = main.tool_list(self.ctx)
        self.switches["pi-subagent-bridge"] = False
        (self.ctx.root / "harnesses.json").write_text(json.dumps(self.switches))
        self.assertEqual(main.tool_list(self.ctx), native_tools)
        goals = main.bridge_goals(self.ctx)
        self.assertEqual(goals[:3], ["claude-mcp", "pi-mcp", "opencode-mcp"])
        self.assertIn("pi-auth", goals)
        self.assertIn("mail-mcp", goals)
        graph = main.graph(self.ctx, [], setup=True)
        cleanup = {task.name for task in graph.select(goals[:3]).order()}
        self.assertEqual(cleanup, {"links", "claude-mcp", "pi-mcp", "opencode-mcp"})
        with patch.object(main, "command") as run:
            run.return_value.returncode = 0
            self.assertIn("absent", main.bridge_status(self.ctx).detail)
            self.assertIn("absent", main.pi_bridge_status(self.ctx).detail)
        with patch.object(main, "tool_list", return_value=["python3"]):
            server = main.Context(self.ctx.root, self.ctx.home, "linux", "server", self.ctx.env)
            defaults = main.default_goals(server)
        self.assertTrue(set(goals[:3]) <= set(defaults))
        self.assertNotIn("pi-auth", defaults)

    def test_disabled_explicit_install_stops_before_dependencies(self):
        with patch.object(main, "context", return_value=self.ctx), \
                patch.object(main, "graph", side_effect=AssertionError("constructed install graph")):
            with self.assertRaisesRegex(main.GraphError, "disabled in harnesses.json: cmd"):
                main.main(["tools", "cmd"])

    def test_an_unmigrated_ownership_record_alone_fails_doctor_but_not_plan(self):
        home = self.ctx.home
        ctx = main.Context(self.ctx.root, home, "darwin", "desktop", {"HOME": str(home), "XDG_STATE_HOME": str(self.ctx.root / "state")})
        previous = home / ".local/state/sync/dl-owned"
        passing = subprocess.CompletedProcess([], 0, "", "")
        statuses = {}
        with patch.object(main, "context", return_value=ctx), patch.object(main, "tool_list", return_value=[]), \
                patch.object(main, "default_goals", return_value=[]), patch.object(main, "desktop_warnings", return_value=[]), \
                patch.object(main, "command", return_value=passing), patch("auth.login_lines", return_value=[]), \
                patch("sys.stdout", io.StringIO()):
            for unmigrated in (False, True):
                if unmigrated:
                    previous.parent.mkdir(parents=True)
                    previous.write_text("F\t/x\n")
                statuses[unmigrated] = (main.main(["plan"]), main.main(["doctor"]))
        self.assertEqual(statuses, {False: (0, 0), True: (0, 1)})
        self.assertEqual(previous.read_text(), "F\t/x\n")
        self.assertFalse((self.ctx.root / "state").exists())

    def test_alternate_target_links_never_touch_home(self):
        target = self.ctx.root / "fixture-home"
        target.mkdir()
        source = self.ctx.root / "dotfiles/base/.profile"
        source.parent.mkdir(parents=True)
        source.write_text("managed")
        env = {**self.ctx.env, "XDG_STATE_HOME": str(self.ctx.root / "state")}
        ctx = main.Context(self.ctx.root, self.ctx.home, "darwin", "desktop", env, target)
        # Only the pinact migration is external; planning and application are Python.
        with patch.object(main, "command") as run:
            run.return_value.returncode = 0
            main.apply_links(ctx)
        self.assertEqual(ctx.link_state, target / ".local/state/sync/dl-owned")
        self.assertEqual(ctx.state, self.ctx.root / "state/sync/dl-owned")
        self.assertIn(("F", target / ".profile"), main.records(ctx.link_state))
        self.assertTrue((target / ".profile").is_symlink())
        self.assertFalse((self.ctx.home / ".profile").exists())
        self.assertFalse((self.ctx.root / "state").exists())

    def test_alt_target_blocks_host_mutations(self):
        target = self.ctx.root / "fixture-home"
        target.mkdir()
        ctx = main.Context(self.ctx.root, self.ctx.home, "darwin", "desktop", self.ctx.env, target)
        with patch.object(main, "context", return_value=ctx):
            for operation in ([], ["tools", "cmd"], ["bridge"], ["uninstall"]):
                with self.subTest(operation=operation), self.assertRaisesRegex(main.GraphError, "TARGET different from HOME"):
                    main.main(list(operation))

    def test_apply_tool_merges_claims_and_removals(self):
        from ownership import read_manifest, records
        ownership = self.ctx.state
        ownership.parent.mkdir(parents=True, exist_ok=True)
        ownership.write_text("D\t/home/old-release\n")
        installed = self.ctx.home / ".local/bin/fd"
        installed.parent.mkdir(parents=True, exist_ok=True)
        installed.write_text("binary")
        installed.chmod(0o755)

        class FakeInstaller:
            def __init__(self, *args, **kwargs):
                self.claims = [("F", installed)]
                self.removed = {Path("/home/old-release")}
                self.changed = True

            def install(self, tool):
                pass

        with patch.object(main, "Installer", FakeInstaller):
            main.apply_tool(self.ctx, "fd")
        self.assertEqual(records(ownership), {("F", installed)})
        self.assertIn(str(installed), read_manifest(ownership))

    def test_global_link_plan_replaces_stale_other_layer(self):
        from links import discover
        from link_plan import plan_links
        from link_apply import apply
        base = self.ctx.root / "dotfiles/base"
        other = self.ctx.root / "dotfiles/darwin"
        base.mkdir(parents=True)
        other.mkdir(parents=True)
        source = base / ".moved"
        source.write_text("original")
        ctx = self.ctx
        plan = plan_links(discover(ctx.root, ctx.home, "darwin"), ctx.state)
        apply(plan, ctx.state)
        new = other / ".moved"
        source.rename(new)
        plan = plan_links(discover(ctx.root, ctx.home, "darwin"), ctx.state)
        self.assertEqual([item.kind for item in plan.actions], ["replace"])
        apply(plan, ctx.state)
        self.assertEqual((ctx.home / ".moved").resolve(), new)

    def test_server_profile_can_select_bridges_on_demand(self):
        server = main.Context(self.ctx.root, self.ctx.home, "linux", "server", self.ctx.env)
        with patch.object(main, "is_alpine", return_value=False):
            dag = main.graph(server, ["python3"], setup=True).select(["claude-mcp"])
        names = {task.name for task in dag.order()}
        self.assertTrue({"links", "tool:nodejs", "claude-mcp"} <= names)
        with patch.object(main, "tool_list", return_value=["python3"]):
            defaults = main.default_goals(server)
        self.assertNotIn("claude-mcp", defaults)
        self.assertNotIn("pi-mcp", defaults)
        self.assertNotIn("pi-auth", defaults)
        self.assertNotIn("opencode-mcp", defaults)

    def test_pi_auth_needs_only_links_and_pi(self):
        dag = main.graph(self.ctx, [], setup=True).select(["pi-auth"])
        self.assertEqual({task.name for task in dag.order()}, {"links", "tool:nodejs", "tool:pi", "pi-auth"})

    def test_tools_pi_seeds_default_auth_and_preserves_existing_entries(self):
        auth = self.ctx.home / ".pi/agent/auth.json"
        auth.parent.mkdir(parents=True)
        original = {"devin": {"type": "api_key", "key": "synthetic"}}
        auth.write_text(json.dumps(original))
        with patch.object(main, "context", return_value=self.ctx), \
                patch.object(main, "installed", return_value=main.Probe(True, "fixture")), \
                patch.object(main, "apply_tool"), \
                patch("sys.stdout", new_callable=io.StringIO):
            self.assertEqual(main.main(["tools", "pi"]), 0)
            seeded = json.loads(auth.read_text())
            self.assertEqual(seeded["devin"], original["devin"])
            self.assertEqual(seeded["opencode-go"], main.pi_auth.ENTRY)
            self.assertEqual(main.main(["tools", "pi"]), 0)
            self.assertEqual(json.loads(auth.read_text()), seeded)
            custom = {"opencode-go": {"type": "api_key", "key": "custom-synthetic"}}
            auth.write_text(json.dumps(custom))
            self.assertEqual(main.main(["tools", "pi"]), 0)
            self.assertEqual(json.loads(auth.read_text()), custom)
            auth.unlink()
            self.assertEqual(main.main(["tools", "pi"]), 0)
            self.assertEqual(json.loads(auth.read_text()), {"opencode-go": main.pi_auth.ENTRY})

    def test_tools_pi_auth_scope_and_switches(self):
        self.assertIn("pi-auth", main.tools_goals(self.ctx, ["pi"]))
        self.assertNotIn("pi-auth", main.tools_goals(self.ctx, ["nodejs"]))
        scoped = main.Context(self.ctx.root, self.ctx.home, self.ctx.platform, self.ctx.profile,
                              {**self.ctx.env, "PI_CODING_AGENT_DIR": str(self.ctx.home / "isolated")})
        self.assertNotIn("pi-auth", main.tools_goals(scoped, ["pi"]))
        for switch in ("pi", "opencode-go"):
            switches = {**self.switches, switch: False}
            (self.ctx.root / "harnesses.json").write_text(json.dumps(switches))
            self.assertNotIn("pi-auth", main.tools_goals(self.ctx, ["pi"]))
        dag = main.graph(self.ctx, ["pi"], setup=False, tools_only=True).select(["pi-auth"])
        self.assertNotIn("links", {task.name for task in dag.order()})

    def test_desktop_default_goals_include_pi_auth(self):
        with patch.object(main, "tool_list", return_value=["python3"]):
            self.assertIn("pi-auth", main.default_goals(self.ctx))

    def test_cargo_test_tools_follow_rustup_and_server_profile(self):
        tools = {"cargo-mutants", "cargo-llvm-cov"}
        linux = main.Context(self.ctx.root, self.ctx.home, "linux", "desktop", self.ctx.env)
        self.assertFalse(tools & set(main.tool_list(linux)))
        rustup = self.ctx.home / ".cargo/bin/rustup"
        rustup.parent.mkdir(parents=True)
        rustup.write_text("#!/bin/sh\n")
        rustup.chmod(0o755)
        self.assertTrue(tools <= set(main.tool_list(linux)))
        server_file = self.ctx.root / "host/alpine/tools-server.txt"
        server_file.parent.mkdir(parents=True)
        server_file.write_text("fd\n")
        server = main.Context(self.ctx.root, self.ctx.home, "linux", "server", self.ctx.env)
        self.assertFalse(tools & set(main.tool_list(server)))

    def test_server_profile_omits_mcp_bridges_from_default_sync(self):
        server = main.Context(self.ctx.root, self.ctx.home, "linux", "server", self.ctx.env)
        with patch.object(main, "tool_list", return_value=["python3"]):
            defaults = main.default_goals(server)
        self.assertNotIn("claude-mcp", defaults)
        self.assertNotIn("pi-mcp", defaults)
        self.assertNotIn("pi-auth", defaults)
        self.assertNotIn("opencode-mcp", defaults)
        self.assertIn("tool:python3", defaults)

    def test_all_delegates_apply_plan_and_doctor_to_the_fleet(self):
        with patch("fleet.main", return_value=0) as fleet_main:
            self.assertEqual(main.main(["apply", "--all"]), 0)
            self.assertEqual(main.main(["plan", "--all"]), 0)
            self.assertEqual(main.main(["doctor", "--all", "--show-all"]), 0)
        self.assertEqual([call.args[0] for call in fleet_main.call_args_list],
                         [["apply"], ["plan"], ["doctor", "--show-all"]])

    def test_all_rejects_display_only_commands_and_json(self):
        with self.assertRaisesRegex(main.GraphError, "hosts apply"):
            main.main(["links", "--all"])
        with patch("fleet.main") as fleet_main:
            with self.assertRaisesRegex(main.GraphError, "--json"):
                main.main(["apply", "--all", "--json"])
            with self.assertRaisesRegex(main.GraphError, "lisa"):
                main.main(["apply", "--all", "lisa"])
        fleet_main.assert_not_called()

    def test_show_all_is_the_display_flag(self):
        self.assertEqual(main.output_flags(["--show-all", "--json"]), ([], True, True))
        self.assertEqual(main.output_flags([]), ([], False, False))


if __name__ == "__main__":
    unittest.main()
