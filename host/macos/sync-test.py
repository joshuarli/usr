#!/usr/bin/env python3

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


class SyncTests(unittest.TestCase):
    def test_macos_sync_does_not_apply_dns_configuration(self):
        planner = (ROOT / "tools/sync/sync_host.xsh").read_text(encoding="utf-8")
        self.assertIn('fp"{context.root}/host/macos/setup-macos".display(), "brew", "packages"', planner)
        self.assertNotIn('"brew", "packages", "dns"', planner)

    def test_dns_remains_an_explicit_setup_step(self):
        setup = (ROOT / "host/macos/setup-macos").read_text(encoding="utf-8")
        self.assertIn("dns)        step_dns ;;", setup)

    def test_tailscale_ssh_remains_an_explicit_setup_step(self):
        setup = (ROOT / "host/macos/setup-macos").read_text(encoding="utf-8")
        self.assertIn("set -- brew packages touchid posix-sh dns", setup)
        self.assertIn("tailscale)  step_tailscale ;;", setup)


if __name__ == "__main__":
    unittest.main()
