import importlib.util
import os
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("admission", HERE / "admission.py")
assert spec is not None and spec.loader is not None
admission = importlib.util.module_from_spec(spec)
spec.loader.exec_module(admission)

# Claude Code 2.1.337 draws spaces with cursor moves, so the stripped screen has none.
CONFIRMATION = ("CodeMode(experimental)\nInCodeMode,ClaudeworksbywritingandrunningJavaScriptthatcallsitstools.\n"
                "❯No,startwithoutit\nYes,turnonCodeMode\nEntertoconfirm·Esctostartwithoutit")
DECLINED = "Claude Codev2.1.337 ⚠Code Mode (experimental) is off for this session, as you chose."


class ClassifyTests(unittest.TestCase):
    def test_states(self) -> None:
        cases = {
            "on": "⚠ Code Mode (experimental) is on · this session can be resumed only with Code Mode on",
            "restart": "Code Mode (experimental) will be on after you quit and start Claude Code again the same way.",
            "needs-confirmation": CONFIRMATION,
            "declined": DECLINED,
        }
        for state, screen in cases.items():
            with self.subTest(state=state):
                result = admission.classify(screen)
                self.assertIsNotNone(result)
                self.assertEqual(result.state, state)
        self.assertIsNone(admission.classify("Claude Codev2.1.337 ❯"))

    def test_unavailable_keeps_its_reason(self) -> None:
        screen = "⚠Code Mode (experimental) isn't available: it isn't offered yet through a gateway or proxy⚠other"
        result = admission.classify(screen)
        self.assertEqual(result.state, "unavailable")
        self.assertIn("gatewayorproxy", result.detail)
        self.assertNotIn("other", result.detail)

    def test_ansi_and_cursor_moves_are_removed(self) -> None:
        raw = b"\x1b[2J\x1b[HCode\x1b[1CMode\x1b[1C(experimental)\x1b[1Cis\x1b[1Con\x1b]0;title\x07"
        self.assertEqual(admission.classify(admission.text_of(raw)).state, "on")


class ProbeTests(unittest.TestCase):
    """The PTY driver against a fake CLI: classify, never type, and always reap the child."""

    def run_fake(self, script: str, timeout: float = 10) -> "admission.Admission":
        path = Path(os.environ.get("TMPDIR", "/tmp")) / f"fake-claude-{os.getpid()}-{self._testMethodName}"
        path.write_text(f"#!{sys.executable}\nimport sys, time, signal\n{script}")
        path.chmod(0o755)
        self.addCleanup(path.unlink)
        result, _ = admission.probe([str(path)], HERE, {"PATH": os.environ.get("PATH", "")}, timeout=timeout)
        return result

    def test_reports_confirmation_without_answering_it(self) -> None:
        result = self.run_fake("print('Yes, turn on Code Mode', flush=True)\n"
                               "line = sys.stdin.readline()\nprint('ANSWERED' if line else '', flush=True)\ntime.sleep(60)\n")
        self.assertEqual(result.state, "needs-confirmation")
        self.assertLess(result.seconds, 10)

    def test_a_child_that_floods_output_is_still_reaped(self) -> None:
        result = self.run_fake("signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
                               "print('Code Mode (experimental) is on', flush=True)\n"
                               "while True:\n    sys.stdout.write('x' * 65536)\n", timeout=5)
        self.assertEqual(result.state, "on")

    def test_no_banner_times_out(self) -> None:
        self.assertEqual(self.run_fake("time.sleep(60)\n", timeout=1).state, "no-banner")


if __name__ == "__main__":
    unittest.main()
