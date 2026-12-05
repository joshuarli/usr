import importlib.util
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("notices", HERE / "notices.py")
assert spec is not None and spec.loader is not None
notices = importlib.util.module_from_spec(spec)
spec.loader.exec_module(notices)


class RenderTest(unittest.TestCase):
    def setUp(self) -> None:
        self.root = Path(tempfile.mkdtemp(dir=os.environ.get("TMPDIR")))
        self.addCleanup(shutil.rmtree, self.root)

    def crate(self, name: str, license: str, text: str | None = "Copyright (c) Example\n\nPermission...\n") -> "notices.Crate":
        directory = self.root / name
        directory.mkdir()
        if text is not None:
            (directory / "LICENSE-MIT").write_text(text)
        return notices.Crate(name, "1.0.0", license, directory)

    def test_includes_each_crate_license_text_in_name_order(self) -> None:
        text = notices.render([self.crate("zeta", "MIT", "zeta notice\n"),
                               self.crate("alpha", "Unlicense OR MIT", "alpha notice\n")], "musl notice\n")
        self.assertLess(text.index("alpha 1.0.0 (Unlicense OR MIT, used under MIT)\n\nalpha notice"),
                        text.index("zeta 1.0.0 (MIT, used under MIT)\n\nzeta notice"))
        self.assertIn("Rust standard library", text)
        self.assertTrue(text.endswith("musl notice\n"))

    def test_rejects_a_crate_that_does_not_offer_mit_alone(self) -> None:
        for license in ("Apache-2.0", "(MIT OR Apache-2.0) AND Unicode-3.0", "MIT-0", ""):
            with self.subTest(license=license), self.assertRaisesRegex(ValueError, "does not offer MIT"):
                notices.render([self.crate(f"c{len(license)}", license)], "musl\n")

    def test_rejects_a_crate_without_license_mit(self) -> None:
        with self.assertRaisesRegex(ValueError, "no readable LICENSE-MIT"):
            notices.render([self.crate("bare", "MIT OR Apache-2.0", None)], "musl\n")


@unittest.skipUnless(shutil.which("cargo"), "cargo is not installed")
class CheckedInTest(unittest.TestCase):
    def test_checked_in_notices_match_cargo_lock(self) -> None:
        result = subprocess.run([sys.executable, "-I", str(HERE / "notices.py"), "--check"],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
