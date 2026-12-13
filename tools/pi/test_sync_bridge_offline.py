#!/usr/bin/env python3
"""Prove sh sync bridge is npm-free from a fresh user HOME.

CI-only: installs an ignored bridge node_modules symlink in this checkout.
Use a disposable checkout to avoid disturbing an existing developer setup.
"""
from __future__ import annotations

import contextlib
import io
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
BRIDGE_LINK = ROOT / "tools/pi-subagent-bridge/node_modules"
sys.path.insert(0, str(ROOT / "tools/sync"))
sys.path.insert(0, str(ROOT / "tools/pi"))
from harnesses import bridge_enabled, read_switches  # noqa: E402
from pi_offline import PACKAGES  # noqa: E402
from release_cache import seed  # noqa: E402
import xsh_prepared  # noqa: E402


def read_node_pin() -> str:
    module = ROOT / "tools/sync/sync_node.xsh"
    match = re.search(r'^const NODEJS_VERSION = "([0-9.]+)"$', module.read_text(), re.MULTILINE)
    if match is None:
        raise ValueError(f"missing Node.js pin in {module}")
    pin = match.group(1)
    assert isinstance(pin, str)
    return pin


def node_release_matches(version: str) -> bool:
    return version == read_node_pin()


def skip_reason(node: str | None, version: str, link: Path) -> str | None:
    if not node:
        return "Node.js unavailable"
    if not node_release_matches(version):
        return f"Requires Node.js {read_node_pin()}; found {version}"
    if link.exists() or link.is_symlink():
        return f"Refusing to change the existing developer bridge installation {link}; run this test in a disposable checkout to exercise the no-npm journey"
    return None


class NodeReleaseSelection(unittest.TestCase):
    def test_rejects_other_node_releases(self) -> None:
        self.assertTrue(node_release_matches(read_node_pin()))
        self.assertFalse(node_release_matches("26.12.0"))
        self.assertFalse(node_release_matches("27.0.0"))


class SkipReporting(unittest.TestCase):
    def test_existing_installation_is_named_as_the_reason(self) -> None:
        with tempfile.TemporaryDirectory() as scratch:
            reason = skip_reason("/bin/node", read_node_pin(), Path(scratch))
        self.assertIsNotNone(reason)
        self.assertIn("existing developer bridge installation", str(reason))
        self.assertIn(scratch, str(reason))

    def test_a_skipped_journey_prints_why_to_stderr(self) -> None:
        printed = io.StringIO()
        with tempfile.TemporaryDirectory() as scratch, mock.patch.object(sys.modules[__name__], "BRIDGE_LINK", Path(scratch)), \
                contextlib.redirect_stderr(printed):
            result = unittest.TextTestRunner(stream=io.StringIO()).run(
                unittest.defaultTestLoader.loadTestsFromTestCase(BridgeOfflineEndToEnd))
        self.assertEqual(1, len(result.skipped))
        self.assertEqual(f"SKIPPED test_sync_bridge_offline: {result.skipped[0][1]}\n", printed.getvalue())


class BridgeOfflineEndToEnd(unittest.TestCase):
    def test_fresh_home_and_second_sync_do_not_invoke_npm(self) -> None:
        node = shutil.which("node")
        version = subprocess.run([node, "-p", "process.versions.node"],
                                 capture_output=True, text=True, check=True).stdout.strip() if node else ""
        if reason := skip_reason(node, version, BRIDGE_LINK):
            print(f"SKIPPED test_sync_bridge_offline: {reason}", file=sys.stderr)
            self.skipTest(reason)
        assert node
        xsh, buildlib = xsh_prepared.runtime()
        self.assertTrue(xsh, xsh_prepared.unavailable())
        scratch_root = ROOT / ".work/tmp"
        scratch_root.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="usr-bridge-no-npm-", dir=scratch_root) as scratch:
            base = Path(scratch)
            home = base / "home"
            bindir = home / ".local/bin"
            bindir.mkdir(parents=True)
            # Mimic an already-managed Node 26 installation. Node's sync task
            # reconciles on every run; a foreign launcher would be rejected.
            # The only npm operation permitted here is --version, which makes
            # no network request. All npm installs, views and updates are poisoned.
            osname = platform.system().lower()
            machine = platform.machine().lower()
            arch = "arm64" if machine in ("aarch64", "arm64") else "x64"
            if osname == "darwin":
                target = "darwin-" + arch
            else:
                glibc = subprocess.run(["getconf", "GNU_LIBC_VERSION"],
                                       capture_output=True, text=True).returncode == 0
                target = "linux-" + arch + ("" if glibc else "-musl")
            release = home / ".local/share/nodejs" / f"{version}-npm11.20.0-{target}"
            nodebin = release / "bin"
            nodebin.mkdir(parents=True)
            (nodebin / "node").symlink_to(node)
            marker = base / "forbidden-npm-invocations"
            npm = nodebin / "npm"
            npm.write_text(
                '#!/bin/sh\n'
                'if [ "$1" = --version ]; then printf "11.20.0\\n"; exit 0; fi\n'
                'printf "%s\\n" "$*" >> "$NPM_FORBIDDEN_LOG"\n'
                'exit 97\n'
            )
            npm.chmod(0o755)
            npx = nodebin / "npx"
            npx.write_text('#!/bin/sh\nexit 97\n')
            npx.chmod(0o755)
            opencode = bindir / "opencode"
            opencode.write_text('#!/bin/sh\nif [ "$1/$2" = service/status ]; then printf "stopped\\n"; exit 0; fi\nexit 98\n')
            opencode.chmod(0o755)
            current = home / ".local/share/nodejs/current"
            current.symlink_to(release, target_is_directory=True)
            for tool in ("node", "npm", "npx"):
                (bindir / tool).symlink_to(current / "bin" / tool)
            config = home / ".offline-opencode/opencode/opencode.json"
            config.parent.mkdir(parents=True)
            config.write_text(json.dumps({
                "mcp": {
                    "servers": {
                        "pi-subagent-bridge": {
                            "type": "local",
                            "command": ["node", "--experimental-strip-types", str(ROOT / "tools/pi-subagent-bridge/src/server.ts")],
                        },
                        "unrelated": {"type": "local", "command": ["node", "other.js"]},
                    },
                },
            }) + "\n")
            env = xsh_prepared.environment(
                base, home=home, path=(bindir,), TARGET=str(home),
                XDG_CONFIG_HOME=str(home / ".offline-opencode"),
                SYNC_FD_XSH=xsh, SYNC_FD_XSH_ENTRY=str(Path(buildlib) / "install.xsh"),
                NPM_FORBIDDEN_LOG=str(marker),
                npm_config_registry="http://127.0.0.1:9",
                PI_OFFLINE="1",
            )
            seed(home / ".cache/usr/pi-releases")
            auth = home / ".pi/agent/auth.json"
            auth.parent.mkdir(parents=True)
            credential = {"type": "api_key", "key": "fixture only"}
            auth.write_text(json.dumps({"unrelated-provider": credential}) + "\n")
            runtime = home / ".local/share/pi-runtime/current"
            receipt = runtime / ".usr-pi-release.json"
            pin = json.loads((ROOT / "tools/pi/runtime.pin.json").read_text())
            try:
                for attempt in range(2):
                    proc = subprocess.run(
                        ["sh", str(ROOT / "sync"), "bridge"],
                        cwd=ROOT, env=env,
                        capture_output=True, text=True, timeout=180)
                    self.assertEqual(proc.returncode, 0,
                                     f"attempt {attempt+1}: {proc.stdout}\n{proc.stderr}")
                    self.assertEqual(json.loads(auth.read_text())["unrelated-provider"], credential)
                    self.assertEqual(json.loads(receipt.read_text())["pin"], pin)
                    self.assertFalse(marker.exists(),
                                     "A Pi setup action invoked npm: " + (
                                         marker.read_text() if marker.exists() else ""))
                pi = bindir / "pi"
                self.assertTrue(pi.is_symlink())
                self.assertTrue(os.access(pi, os.X_OK))
                self.assertEqual(pi.readlink(), runtime / "bin/pi")
                wrapper = pi.resolve().read_text()
                self.assertIn("PI_OFFLINE=1", wrapper)
                self.assertIn("pi-subagents/index.js", wrapper)
                self.assertNotIn("agent-intercom", wrapper)
                if bridge_enabled(read_switches(ROOT)):
                    self.assertEqual(os.readlink(BRIDGE_LINK),
                                     str(home / ".local/share/pi-runtime/current/node_modules"))
                else:
                    self.assertFalse(BRIDGE_LINK.exists())
                    self.assertFalse(BRIDGE_LINK.is_symlink())
                self.assertTrue((home / ".pi/agent/mcp.json").is_file())
                self.assertTrue((home / ".claude.json").is_file())
                # OpenCode never registers the bridge; an owned entry is removed, unrelated entries preserved.
                opencode_data = json.loads(config.read_text())
                opencode_servers = opencode_data.get("mcp", {}).get("servers", {})
                self.assertNotIn("pi-subagent-bridge", opencode_servers)
                self.assertNotIn("usr-opencode-worker", opencode_servers)
                self.assertEqual({"type": "local", "command": ["node", "other.js"]},
                                 opencode_servers.get("unrelated"))
                claude = json.loads((home / ".claude.json").read_text())
                self.assertEqual(claude.get("mcpServers", {}).get("agent-mail"),
                                 {"type": "stdio", "command": "agent-mail", "args": ["mcp"]})
                pi_mail = json.loads((home / ".pi/agent/mcp.json").read_text())
                # Direct exposure keeps mail callable when Pi Code Mode is off (docs/roadmap.md).
                self.assertEqual(pi_mail.get("mcpServers", {}).get("agent-mail"),
                                 {"command": "agent-mail", "args": ["mcp"], "exposure": "direct"})
                for document in (claude, pi_mail):
                    self.assertEqual("pi-subagent-bridge" in document.get("mcpServers", {}),
                                     bridge_enabled(read_switches(ROOT)))
                self.assertFalse((home / ".pi/agent/intercom").exists())
                self.assertFalse((home / ".local/share/agent-intercom").exists())
                for retired in ("claude-intercom-mcp", "codex-intercom-mcp"):
                    self.assertFalse((bindir / retired).exists())
                codex_config = (home / ".codex/config.toml").read_text()
                self.assertIn("[mcp_servers.agent-mail]", codex_config)
                self.assertNotIn("codex-intercom", codex_config)
                linked = json.loads((home / ".config/opencode/opencode.json").read_text())
                self.assertEqual(linked["mcp"]["servers"]["agent-mail"],
                                 {"type": "local", "command": ["agent-mail", "mcp"]})
                self.assertFalse((home / ".config/opencode/plugins").exists())
                proc = subprocess.run([str(pi), "--version"],
                                      cwd=base, env=env,
                                      capture_output=True, text=True, timeout=30)
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                self.assertIn(PACKAGES["@earendil-works/pi-coding-agent"], proc.stdout)
                for subcommand in ("update", "install"):
                    refused = subprocess.run([str(pi), subcommand, "npm:bad@latest"],
                                             cwd=base, env=env, capture_output=True,
                                             text=True, timeout=15)
                    self.assertEqual(refused.returncode, 64)
                    self.assertIn("/pi-update", refused.stderr)
                self.assertFalse(marker.exists())
            finally:
                if BRIDGE_LINK.is_symlink() and os.readlink(BRIDGE_LINK) == str(home / ".local/share/pi-runtime/current/node_modules"):
                    BRIDGE_LINK.unlink()


if __name__ == "__main__":
    unittest.main()
