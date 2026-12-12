#!/usr/bin/env python3
"""Offline-only Claude bridge registration tests; npm is forbidden in the fixture."""
import json
import os
import platform
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "tools/sync/claude-worker.py"
OFFLINE = REPO / "tools/sync/pi_offline.py"
RELEASE = REPO / "tools/sync/pi_release.py"
PACKAGES = {
    "@earendil-works/pi-coding-agent": "1.10.0",
    "pi-subagents": "0.90.0",
    "pi-muse-subscription": "0.1.0",
}


class ClaudeWorkerSyncTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="usr-offline-claude-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.home = self.root / "home"
        self.home.mkdir()
        sync = self.root / "tools/sync"
        sync.mkdir(parents=True)
        shutil.copy2(SCRIPT, sync / SCRIPT.name)
        shutil.copy2(OFFLINE, sync / OFFLINE.name)
        shutil.copy2(RELEASE, sync / RELEASE.name)
        shutil.copy2(REPO / "tools/sync/harnesses.py", sync / "harnesses.py")
        self.switches = json.loads((REPO / "harnesses.json").read_text())
        self.switches["pi-subagent-bridge"] = True
        (self.root / "harnesses.json").write_text(json.dumps(self.switches))
        self.script = sync / SCRIPT.name
        self.project = self.root / "tools/pi-subagent-bridge"
        (self.project / "src").mkdir(parents=True)
        (self.project / "src/server.ts").write_text("export {}\n")
        (self.project / "package.json").write_text(json.dumps({
            "dependencies": PACKAGES
        }))
        bin_dir = self.root / "bin"
        bin_dir.mkdir()
        (bin_dir / "node").write_text("#!/bin/sh\nprintf 'v26.13.1\\n'\n")
        (bin_dir / "node").chmod(0o755)
        (bin_dir / "npm").write_text("#!/bin/sh\necho illegal-npm >&2\nexit 99\n")
        (bin_dir / "npm").chmod(0o755)
        (bin_dir / "opencode").write_text("#!/bin/sh\nif [ \"$1\" = service ]; then echo stopped; exit 0; fi\nexit 1\n")
        (bin_dir / "opencode").chmod(0o755)
        self.env = dict(os.environ, HOME=str(self.home), XDG_CONFIG_HOME=str(self.home / ".config"),
                        XDG_DATA_HOME=str(self.home / ".local/share"), XDG_CACHE_HOME=str(self.home / ".cache"),
                        XDG_STATE_HOME=str(self.home / ".local/state"),
                        PATH=str(bin_dir) + os.pathsep + os.environ.get("PATH", ""))
        self.env.pop("OPENCODE", None)
        self.config = self.home / ".claude.json"
        self.config.parent.mkdir(parents=True, exist_ok=True)
        sha = "a" * 64
        arch = {"x86_64": "x64", "aarch64": "arm64", "arm64": "arm64"}.get(platform.machine().lower(), "x64")
        key = platform.system().lower() + "-" + arch
        triple = {"darwin-arm64": "aarch64-apple-darwin", "linux-x64": "x86_64-unknown-linux-musl",
                  "linux-arm64": "aarch64-unknown-linux-musl"}[key]
        pin = {"schema": 1, "release_url": "https://example.invalid/pi/", "builder_revision": "b" * 40,
               "profile": "full", "version": "1.5.0", "provenance_sha256": "c" * 64,
               "targets": {key: {"archive": "pi-full-1.5.0-" + triple + ".tar.xz", "sha256": sha, "bytes": 1}}}
        (self.root / "tools/pi").mkdir(parents=True)
        (self.root / "tools/pi/runtime.pin.json").write_text(json.dumps(pin))
        self.prefix = self.home / ".local/share/pi-runtime"
        self.runtime = self.prefix / "releases" / sha
        for name, version in PACKAGES.items():
            pkg = self.runtime / "node_modules" / name
            pkg.mkdir(parents=True)
            (pkg / "package.json").write_text(json.dumps({"version":version}))
        cli = self.runtime / "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"
        cli.parent.mkdir(parents=True)
        cli.write_text("export {}")
        (self.runtime / ".usr-pi-release.json").write_text(json.dumps({"pin": pin, "target": key, "files": {}}))
        (self.prefix / ".usr-pi-releases").touch()
        (self.prefix / "current").symlink_to("releases/" + sha)

    def action(self, cmd, success=True):
        result = subprocess.run([sys.executable, "-I", str(self.script), cmd],
                                env=self.env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result

    def servers(self):
        value = json.loads(self.config.read_text())
        return value["mcp"]["servers"] if "claude" == "opencode" else value["mcpServers"]

    def test_offline_install_check_remove_and_idempotence(self):
        self.assertIn("OFFLINE:", self.action("plan").stdout)
        self.assertFalse((self.project / "node_modules").exists())
        self.action("check", success=False)
        self.action("install")
        self.assertTrue((self.project / "node_modules").is_symlink())
        self.assertEqual((self.project / "node_modules").resolve(), (self.runtime / "node_modules").resolve())
        self.assertIn("pi-subagent-bridge", self.servers())
        self.action("check")
        before = self.config.read_bytes()
        self.action("install")
        self.assertEqual(self.config.read_bytes(), before)
        self.action("remove")
        self.assertNotIn("pi-subagent-bridge", self.servers())

    def test_foreign_bridge_dependency_directory_is_preserved(self):
        foreign = self.project / "node_modules/.pnpm"
        foreign.mkdir(parents=True)
        (foreign / "do-not-delete").write_text("sentinel")
        self.action("install", success=False)
        self.assertEqual((foreign / "do-not-delete").read_text(), "sentinel")

    def test_foreign_registration_is_preserved(self):
        if "claude" == "opencode":
            document = {"mcp": {"servers": {"pi-subagent-bridge": {"type":"remote","url":"https://example.com"}}}}
        else:
            document = {"mcpServers":{"pi-subagent-bridge":{"command":"another","args":["different"]}}}
        self.config.write_text(json.dumps(document))
        self.action("install", success=False)
        self.assertEqual(json.loads(self.config.read_text()), document)
        self.assertFalse((self.project / "node_modules").exists())

    def test_runtime_unavailable_fails_closed(self):
        (self.runtime / ".usr-pi-release.json").unlink()
        self.action("install", success=False)
        self.assertFalse((self.project / "node_modules").exists())

    def test_legacy_owned_registration_migrates(self):
        self.action("install")
        data = json.loads(self.config.read_text())
        servers = data["mcp"]["servers"] if "claude" == "opencode" else data["mcpServers"]
        servers["usr-opencode-worker"] = dict(servers["pi-subagent-bridge"])
        self.config.write_text(json.dumps(data))
        self.action("check", success=False)
        self.action("install")
        self.assertNotIn("usr-opencode-worker", self.servers())

    def test_disabled_bridge_reconciles_owned_entries_without_runtime(self):
        self.action("install")
        data = json.loads(self.config.read_text())
        data["mcpServers"]["usr-opencode-worker"] = dict(data["mcpServers"]["pi-subagent-bridge"])
        data["mcpServers"]["unrelated"] = {"command": "keep", "args": []}
        data["unrelatedSetting"] = "keep"
        self.config.write_text(json.dumps(data))
        self.switches["pi-subagent-bridge"] = False
        (self.root / "harnesses.json").write_text(json.dumps(self.switches))
        (self.runtime / ".usr-pi-release.json").unlink()
        (self.project / "node_modules").unlink()
        self.assertIn("unregister disabled", self.action("plan").stdout)
        self.action("check", success=False)
        self.action("install")
        self.assertEqual(self.servers(), {"unrelated": {"command": "keep", "args": []}})
        self.assertEqual(json.loads(self.config.read_text())["unrelatedSetting"], "keep")
        self.assertFalse((self.project / "node_modules").exists())
        self.assertFalse((self.home / ".local/state/sync/claude-mcp-owner.json").exists())
        self.action("check")
        before = self.config.read_bytes()
        self.action("install")
        self.assertEqual(self.config.read_bytes(), before)
        self.assertEqual(self.action("plan").stdout, "")

    def test_disabled_bridge_preserves_foreign_registration(self):
        self.switches["pi-subagent-bridge"] = False
        (self.root / "harnesses.json").write_text(json.dumps(self.switches))
        data = {"mcpServers": {"pi-subagent-bridge": {"command": "foreign", "args": []}}}
        self.config.write_text(json.dumps(data))
        self.action("install", success=False)
        self.assertEqual(json.loads(self.config.read_text()), data)
        self.assertFalse((self.project / "node_modules").exists())

    def test_disabled_bridge_fresh_home_does_not_create_configuration(self):
        self.switches["pi-subagent-bridge"] = False
        (self.root / "harnesses.json").write_text(json.dumps(self.switches))
        (self.runtime / ".usr-pi-release.json").unlink()
        self.action("install")
        self.action("check")
        self.assertFalse(self.config.exists())
        self.assertFalse((self.project / "node_modules").exists())


if __name__ == "__main__":
    unittest.main()
