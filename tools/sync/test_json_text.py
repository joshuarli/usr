"""sync_json_text.xsh against Python's json module: key order, member edits and `json.dumps(indent=2)` text."""

import json
import os
import sys
import random
import subprocess
import tempfile
import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
XSH = os.environ.get("SYNC_LINKS_XSH", "")
XSH_BUILDLIB = os.environ.get("SYNC_LINKS_XSH_BUILDLIB", "")
sys.path.insert(0, str(SOURCE))
import xsh_prepared  # noqa: E402
xsh_prepared.pin()
SAMPLES = (
    '{"z": 1, "a": {"y": [1, "é", null, true, false], "b": {}}, "m": [], "k": [[]]}',
    '{"floats": [0.01, 1.50, 100000.0, 1e5, 1.5e-7, 0.12345678901234567891, 1e22, 123456789012345678.0, -0.0, 0.0001, 1e16, 9.999e15, 1e400, -1e400]}',
    '{"ints": [0, -0, -12, 12345678901234567890123]}',
    '{"text": "quote \\" slash \\\\ / \\b\\f\\n\\r\\t \\u0001 \\u001f \\u007f é 中 \\ud83d\\ude00 \\u2028"}',
    '  {\n"spaced" :\t[ 1 , 2 ]  }\n',
    '{"dup": 1, "x": 2, "dup": 3}',
    '[1, {"a": [{}]}, "s"]',
    '{"special": [NaN, Infinity, -Infinity]}',
)


def document(rng: random.Random, depth: int = 0):
    choice = rng.randrange(8 if depth < 4 else 5)
    if choice == 0:
        return rng.randrange(-10**6, 10**6)
    if choice == 1:
        return rng.choice([0.5, 1e-9, 3.14159, -2.5e20, 1e100, 7.0])
    if choice == 2:
        return "".join(rng.choice('ab"\\\n\t\x02é中😀 ') for _ in range(rng.randrange(6)))
    if choice == 3:
        return rng.choice([True, False, None])
    if choice == 4:
        return ""
    if choice == 5:
        return [document(rng, depth + 1) for _ in range(rng.randrange(4))]
    keys = [rng.choice(["k", "b", "a", "é", "z9", "mcpServers"]) + str(index) for index in range(rng.randrange(5))]
    rng.shuffle(keys)
    return {key: document(rng, depth + 1) for key in keys}


@unittest.skipUnless(XSH and XSH_BUILDLIB, "set SYNC_LINKS_XSH and SYNC_LINKS_XSH_BUILDLIB to test the XSH executor")
class JsonTextTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.file = Path(self.temp.name) / "doc.json"

    def xsh(self, text: str, *args: str) -> str:
        self.file.write_text(text, encoding="utf-8")
        env = dict(os.environ, XSH_MODULE_PATH=f"{XSH_BUILDLIB}:{SOURCE}")
        result = subprocess.run([XSH, str(SOURCE / "test_json_text_driver.xsh"), "--", args[0], str(self.file), *args[1:]],
                                env=env, encoding="utf-8", capture_output=True, timeout=60, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.removesuffix("\n")

    def assert_render(self, text: str) -> None:
        for ascii_only in (False, True):
            expected = json.dumps(json.loads(text), ensure_ascii=ascii_only, indent=2)
            self.assertEqual(self.xsh(text, "render", "ascii" if ascii_only else "utf8"), expected, text)

    def test_samples_render_as_python(self):
        for text in SAMPLES:
            self.assert_render(text)

    def test_random_documents_render_as_python(self):
        rng = random.Random(20261204)
        for _ in range(40):
            self.assert_render(json.dumps(document(rng), ensure_ascii=rng.random() < 0.5))

    def test_flat_rendering_matches_json_dumps_defaults(self):
        rng = random.Random(20261205)
        texts = list(SAMPLES) + [json.dumps(document(rng), ensure_ascii=rng.random() < 0.5) for _ in range(40)]
        for text in texts:
            for ascii_only in (False, True):
                expected = json.dumps(json.loads(text), ensure_ascii=ascii_only)
                self.assertEqual(self.xsh(text, "flat", "ascii" if ascii_only else "utf8"), expected, text)

    def test_invalid_documents_are_refused_like_python(self):
        for text in ('{"a": 1,}', '[1 2]', '{"a" 1}', '"open', '{"a": 01}', '[1] [2]', '', '{"a": tru}', '[-]', '{1: 2}', '{"a": "x\ty"}', '["\n"]'):
            with self.assertRaises(ValueError):
                json.loads(text)
            self.file.write_text(text, encoding="utf-8")
            env = dict(os.environ, XSH_MODULE_PATH=f"{XSH_BUILDLIB}:{SOURCE}")
            result = subprocess.run([XSH, str(SOURCE / "test_json_text_driver.xsh"), "--", "render", str(self.file), "utf8"],
                                    env=env, encoding="utf-8", capture_output=True, timeout=60, check=False)
            self.assertNotEqual(result.returncode, 0, text)
            self.assertIn("invalid JSON", result.stderr, text)

    def test_member_edits_match_python_dict_order(self):
        base = '{"first": 1, "mcpServers": {"a": 1}, "dup": 0, "last": [2], "dup": 4}'
        for action, key, value in (("remove", "first", None), ("remove", "last", None), ("remove", "dup", None),
                                   ("remove", "missing", None), ("set", "first", '{"type": "stdio", "args": []}'),
                                   ("set", "new", '"value"'), ("set", "dup", "9"), ("set", "last", "[]")):
            data = json.loads(base)
            if action == "remove":
                data.pop(key, None)
            else:
                data[key] = json.loads(value)
            expected = json.dumps(data, ensure_ascii=False, indent=2)
            arguments = [action, "utf8", key] + ([value] if value is not None else [])
            self.assertEqual(self.xsh(base, *arguments), expected, (action, key))
        self.assertEqual(self.xsh("{}", "set", "utf8", "k", "1"), json.dumps({"k": 1}, indent=2))
        self.assertEqual(self.xsh('{"k": 1}', "remove", "utf8", "k"), "{}")


if __name__ == "__main__":
    unittest.main()
