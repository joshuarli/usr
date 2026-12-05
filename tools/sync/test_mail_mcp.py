#!/usr/bin/env python3
"""Install, migrate and uninstall usr's agent-mail MCP registration in a scratch HOME."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest
from typing import cast

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/sync"))
import mail_mcp  # noqa: E402

CLAUDE_ENTRY = {"type": "stdio", "command": "agent-mail", "args": ["mcp"]}
PI_ENTRY = {"command": "agent-mail", "args": ["mcp"], "exposure": "direct"}


class Home(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="usr-mail-mcp-")
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name) / "home"
        self.home.mkdir()
        self.env = {
            "HOME": str(self.home),
            "XDG_DATA_HOME": str(self.home / ".local/share"),
            "XDG_CONFIG_HOME": str(self.home / ".config"),
            "XDG_STATE_HOME": str(self.home / ".local/state"),
            "PATH": "/usr/bin:/bin",
        }
        self.claude = self.home / ".claude.json"
        self.pi = self.home / ".pi/agent/mcp.json"

    def call(self, action: str) -> int:
        return {"install": mail_mcp.install, "check": mail_mcp.check, "remove": mail_mcp.remove}[action](self.env)

    def servers(self, file: Path) -> dict[str, object]:
        return cast(dict[str, object], json.loads(file.read_text())["mcpServers"])

    def write(self, relative: str, body: str) -> Path:
        path = self.home / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(body)
        return path

    def legacy_installation(self) -> None:
        root = self.home / ".local/share/agent-intercom"
        for name in ("agent-intercom-claude", "agent-intercom-codex"):
            directory = root / name
            directory.mkdir(parents=True)
            (directory / "package.json").write_text(json.dumps({"name": f"@dataforxyz/{name}"}))
            (directory / "dist").mkdir()
            (directory / "dist/claude-server.mjs").write_text("// companion\n")
        (root / "agent-intercom-claude/.usr-companion.json").write_text(
            json.dumps({"companion": "agent-intercom-claude", "pin": {}, "files": {}}))
        self.claude.write_text(json.dumps({
            "mcpServers": {"claude-intercom": {
                "command": str(self.home / ".local/bin/claude-intercom-mcp"), "args": []}}}, indent=2) + "\n")
        shim = self.write(".local/bin/claude-intercom-mcp",
                          '#!/bin/sh\nexec node "' + str(root / "agent-intercom-claude/dist/claude-server.mjs") + '" "$@"\n')
        shim.chmod(0o755)
        (self.home / ".local/bin/ccim").symlink_to(root / "agent-intercom-claude/dist/claude-server.mjs")
        hook = self.write(".local/bin/claude-intercom-hook", '#!/usr/bin/env node\n// agent-intercom hook\n')
        hook.chmod(0o755)
        self.write(".pi/agent/intercom/config.json", json.dumps({
            "brokerCommand": "node", "brokerArgs": [], "inboundTrigger": "never",
            "confirmSend": True, "usrBrokerProfile": "headless-usr"}, indent=2) + "\n")
        self.write(".config/opencode/opencode.jsonc", json.dumps({
            "$schema": mail_mcp.OPENCODE_SCHEMA,
            "plugins": [str(root / "agent-intercom-opencode")]}, indent=2) + "\n")

    def test_fresh_install_registers_agent_mail_for_claude_and_pi(self):
        self.assertEqual(self.call("install"), 0)
        self.assertEqual(self.servers(self.claude)["agent-mail"], CLAUDE_ENTRY)
        self.assertEqual(self.servers(self.pi)["agent-mail"], PI_ENTRY)
        self.assertEqual(self.call("check"), 0)

    def test_migrate_owned_pi_mail_to_direct_and_keep_other_servers(self):
        self.call("install")
        old = {"command": "/opt/bin/agent-mail", "args": ["mcp"]}
        other = {"command": "other-server", "args": []}
        self.pi.write_text(json.dumps({"mcpServers": {"agent-mail": old, "other": other}}))
        with self.assertRaisesRegex(ValueError, "needs direct exposure"):
            self.call("check")
        self.call("install")
        self.assertEqual(self.servers(self.pi), {"agent-mail": {**old, "exposure": "direct"}, "other": other})
        self.assertEqual(self.call("check"), 0)

    def test_second_install_changes_nothing(self):
        self.assertEqual(self.call("install"), 0)
        before = (self.claude.read_bytes(), self.pi.read_bytes())
        self.assertEqual(self.call("install"), 0)
        self.assertEqual((self.claude.read_bytes(), self.pi.read_bytes()), before)

    def test_check_fails_before_the_registration_exists(self):
        with self.assertRaisesRegex(ValueError, "agent-mail MCP registration is missing"):
            self.call("check")

    def test_existing_entries_are_preserved(self):
        self.claude.write_text(json.dumps({"mcpServers": {"other": {"command": "other", "args": []}},
                                           "projects": {"/repo": {"allowedTools": []}}}, indent=2) + "\n")
        self.assertEqual(self.call("install"), 0)
        data = json.loads(self.claude.read_text())
        self.assertEqual(data["mcpServers"]["other"], {"command": "other", "args": []})
        self.assertEqual(data["projects"], {"/repo": {"allowedTools": []}})
        self.assertEqual(data["mcpServers"]["agent-mail"], CLAUDE_ENTRY)

    def test_a_foreign_agent_mail_entry_is_never_adopted(self):
        self.claude.write_text(json.dumps({"mcpServers": {"agent-mail": {
            "command": "someone-elses-mail", "args": ["serve"]}}}, indent=2) + "\n")
        with self.assertRaisesRegex(ValueError, "already names a different agent-mail"):
            self.call("install")
        self.assertEqual(self.servers(self.claude)["agent-mail"],
                         {"command": "someone-elses-mail", "args": ["serve"]})

    def test_equivalent_agent_mail_entries_need_no_rewrite(self):
        self.claude.write_text(json.dumps({"mcpServers": {"agent-mail": {
            "command": "/opt/bin/agent-mail", "args": ["mcp"]}}}, indent=2) + "\n")
        self.write(".pi/agent/mcp.json", json.dumps({"mcpServers": {"agent-mail": PI_ENTRY}}, indent=2) + "\n")
        self.assertEqual(self.call("install"), 0)
        self.assertEqual(self.servers(self.claude)["agent-mail"],
                         {"command": "/opt/bin/agent-mail", "args": ["mcp"]})
        self.assertEqual(self.call("check"), 0)

    def test_migration_retires_the_earlier_intercom_installation(self):
        self.legacy_installation()
        self.assertEqual(self.call("install"), 0)
        root = self.home / ".local/share/agent-intercom"
        self.assertFalse(root.exists())
        self.assertFalse((self.home / ".local/bin/claude-intercom-mcp").exists())
        self.assertFalse((self.home / ".local/bin/claude-intercom-hook").exists())
        self.assertFalse((self.home / ".local/bin/ccim").exists())
        self.assertFalse((self.home / ".pi/agent/intercom").exists())
        self.assertFalse((self.home / ".config/opencode/opencode.jsonc").exists())
        self.assertNotIn("claude-intercom", self.servers(self.claude))
        self.assertEqual(self.servers(self.claude)["agent-mail"], CLAUDE_ENTRY)
        self.assertEqual(self.call("check"), 0)

    def test_migration_removes_the_pi_brokers_runtime_state(self):
        self.legacy_installation()
        state = self.home / ".pi/agent/intercom"
        for name in ("broker-access.json", "broker-admin.json"):
            (state / name).write_text("{}")
        message = "0" * 64 + ".json"
        for name in ("inbox", "outbox"):
            (state / name).mkdir()
            (state / name / message).write_text("{}")
        (state / "opencode-control").mkdir()
        self.assertEqual(self.call("install"), 0)
        self.assertFalse(state.exists())
        self.assertEqual(self.call("check"), 0)

    def test_pi_state_with_foreign_contents_is_kept(self):
        self.legacy_installation()
        state = self.home / ".pi/agent/intercom"
        (state / "inbox").mkdir()
        (state / "inbox/notes.txt").write_text("mine\n")
        (state / "broker-access.json").mkdir()
        self.assertEqual(self.call("install"), 0)
        self.assertEqual((state / "inbox/notes.txt").read_text(), "mine\n")
        self.assertTrue((state / "broker-access.json").is_dir())
        with self.assertRaisesRegex(ValueError, "retired Pi Intercom configuration is still present"):
            self.call("check")

    def test_unrecognized_files_survive_migration_and_uninstall(self):
        self.legacy_installation()
        root = self.home / ".local/share/agent-intercom"
        (root / "notes").mkdir()
        (root / "notes/keep.txt").write_text("keep\n")
        foreign = self.write(".local/bin/cci", "#!/bin/sh\necho mine\n")
        foreign.chmod(0o755)
        self.write(".config/opencode/opencode.jsonc", json.dumps({
            "$schema": mail_mcp.OPENCODE_SCHEMA,
            "plugins": [str(root / "agent-intercom-opencode"), "/opt/custom-plugin.mjs"]}, indent=2) + "\n")
        self.assertEqual(self.call("install"), 0)
        self.assertEqual((root / "notes/keep.txt").read_text(), "keep\n")
        self.assertEqual(foreign.read_text(), "#!/bin/sh\necho mine\n")
        opencode = json.loads((self.home / ".config/opencode/opencode.jsonc").read_text())
        self.assertEqual(opencode["plugins"], ["/opt/custom-plugin.mjs"])
        self.assertIn("retired Intercom install root", self.call_error("check"))

    def call_error(self, action: str) -> str:
        with self.assertRaises(ValueError) as caught:
            self.call(action)
        return str(caught.exception)

    def test_uninstall_removes_the_registration_and_the_intercom_remnants(self):
        self.legacy_installation()
        self.assertEqual(self.call("install"), 0)
        self.write(".claude.json", json.dumps({"mcpServers": {
            "agent-mail": CLAUDE_ENTRY, "other": {"command": "other", "args": []}}}, indent=2) + "\n")
        self.assertEqual(self.call("remove"), 0)
        self.assertEqual(self.servers(self.claude), {"other": {"command": "other", "args": []}})
        self.assertNotIn("mcpServers", json.loads(self.pi.read_text()))

    def test_uninstall_leaves_a_clean_home_alone(self):
        self.assertEqual(self.call("remove"), 0)
        self.assertFalse(self.claude.exists())
        self.assertFalse(self.pi.exists())

    def test_unreadable_configuration_is_refused(self):
        self.write(".pi/agent/mcp.json", "{not json")
        with self.assertRaisesRegex(ValueError, "cannot parse"):
            self.call("install")

    def test_symlinked_configuration_is_refused(self):
        target = self.write("elsewhere.json", "{}")
        self.pi.parent.mkdir(parents=True, exist_ok=True)
        self.pi.symlink_to(target)
        with self.assertRaisesRegex(ValueError, "refusing symlinked"):
            self.call("install")

    def test_tracked_configuration_registers_agent_mail(self):
        settings = json.loads((ROOT / "dotfiles/base/.claude/settings.json").read_text())
        for event in ("PostToolUse", "UserPromptSubmit", "Stop"):
            commands = [hook["command"] for group in settings["hooks"][event] for hook in group["hooks"]]
            native = [c for c in commands if f'"$h" mail {event};' in c and c.endswith(f"; exec agent-mail hook {event}")]
            self.assertEqual(len(native), 1, commands)
            self.assertNotIn(f"agent-mail hook {event}", commands)
            self.assertNotIn('"$HOME/.local/bin/claude-intercom-hook"', commands)
        codex = (ROOT / "dotfiles/base/.codex/config.toml").read_text()
        self.assertIn('[mcp_servers.agent-mail]\ncommand = "agent-mail"\nargs = ["mcp"]\n', codex)
        self.assertNotIn("codex-intercom", codex)
        opencode = json.loads((ROOT / "dotfiles/base/.config/opencode/opencode.json").read_text())
        self.assertEqual(opencode["mcp"]["servers"]["agent-mail"], {"type": "local", "command": ["agent-mail", "mcp"]})


if __name__ == "__main__":
    unittest.main()
