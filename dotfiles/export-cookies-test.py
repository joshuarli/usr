#!/usr/bin/env python3
"""Known-answer tests for export-cookies.py's Chromium cookie decryption."""

import importlib.util
import sys
import unittest
from pathlib import Path

SCRIPT = Path(__file__).parent / "darwin/.local/bin/export-cookies.py"
KEY = bytes(range(16))
ENCRYPTED = bytes.fromhex(
    "5fbb806e79f3776dfb604ca7ae450fe1270260f95ffd734bcf8e5ea5225978da"
    "373605f2ee4199d21edb37585dfe0bc7"
)


def load_script():
    spec = importlib.util.spec_from_file_location("export_cookies", SCRIPT)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


@unittest.skipUnless(sys.platform == "darwin", "CommonCrypto is macOS-only")
class DecryptChromeValueTests(unittest.TestCase):
    def setUp(self):
        self.cookies = load_script()

    def test_v10_value_strips_host_hash(self):
        value = self.cookies.decrypt_chrome_value(b"v10" + ENCRYPTED, KEY, "example.com")
        self.assertEqual(value, "session=abc123")

    def test_wrong_key_is_rejected(self):
        with self.assertRaises((ValueError, UnicodeDecodeError)):
            self.cookies.decrypt_chrome_value(b"v10" + ENCRYPTED, b"\x01" * 16, "example.com")

    def test_truncated_ciphertext_is_rejected(self):
        with self.assertRaises(ValueError):
            self.cookies.decrypt_chrome_value(b"v10" + ENCRYPTED[:-1], KEY, "example.com")


if __name__ == "__main__":
    unittest.main()
