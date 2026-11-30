"""Check launcher paths when switching runtime profiles."""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sync"))
import pi_offline


class RuntimeProfileTests(unittest.TestCase):
    def test_launcher_uses_selected_profile_and_rejects_unknown_profile(self):
        root = Path("/runtime with spaces")
        for profile, suffix in (("full", "ts"), ("headless-usr", "js")):
            wrapper = pi_offline.wrapper(root, profile)
            self.assertIn(f"pi-subagents/index.{suffix}'", wrapper)
            self.assertIn('"$@"', wrapper)
            self.assertIn("PI_OFFLINE=1", wrapper)
            self.assertIn("pi-devin-local/extensions/index.js", wrapper)
            self.assertIn("if [ -f ", wrapper)
            self.assertIn("set -- --extension ", wrapper)
        with self.assertRaises(KeyError):
            pi_offline.wrapper(root, "unknown")


if __name__ == "__main__":
    unittest.main()
