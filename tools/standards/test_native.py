#!/usr/bin/env python3
"""Compare usr-hook with XSH selection, hook output, exit status and session state."""
from __future__ import annotations

import hashlib
import json
import os
import random
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import tomllib
import unittest
from collections.abc import Iterator
from itertools import batched
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CRATE = ROOT / "tools/usr-hook"
WRAPPER = ROOT / "dotfiles/base/.local/bin/standards"
STANDARDS = ROOT / "dotfiles/base/.agents/standards"
CACHE = os.environ.get("SYNC_XSH_CACHE", str(ROOT / ".work/tmp/standards-xsh-cache"))

PLAIN = frozenset(range(0x20, 0x7F)) | frozenset(range(9, 14))
PATHS = (
    "a.rs", "Cargo.toml", "x.py", "bin/run", "tools/x.sh", "Makefile", "README.md", "src/main.rs", "docs/x.txt",
    "src/bin/tool.rs", "a/b/src/main.rs", ".github/workflows/ci.yml", "svc/.github/workflows/ci.yml",
    ".github/actions/x/action.yml", "action.yaml", "Cargo.lock", "a.min.css", "a.css", "tests/fixtures/x.py",
    "fixtures/a/b.py", "a b.py", "a-b_c.d.sh", "x_darwin.sh", "linux/x.sh", "macos/a.py", "src/watch_linux.rs", "x-macos",
    "tsconfig.build.json", ".oxlintrc.json", "vite.config.mts", "schema.sql", "a/schema.x", "migrations/x/0001.sql",
    "cli/main.go", "cmd/x/main.go", "cli.py", "pkg/__main__.py", "a.TS", "dir.bin/x", "Dockerfile", "images/app.Dockerfile",
    "gen/api_pb2.py", "build.zig.zon", "web/App.tsx", "a/.hidden", "x/y/z/deep.mjs", "pyproject.toml", "bin", "a.sh.bak",
)
TEXTS = (
    "", "\n", "\r\n", "  \n", "x", "#!/bin/sh\n", "#!/bin/sh\r\n", "#!/usr/bin/env -S bash\n", "#!/usr/bin/env python3\n",
    "#!/usr/bin/python3.12\r\nx = 1\n", "x\n#!/bin/sh\n", "#!", "#! /bin/zsh -e\n", "unsafe", "unsafe\n", "_unsafe\n", "unsafe_\n",
    "Unsafe\n", "x unsafe {", "SIGINT\r\n", "trap cleanup INT\n", "trap\tx\tEXIT", "pub fn f() {}\n", "  pub async unsafe extern \"C\" fn f();\n",
    "\tpub(crate) fn f() {}\n", "pub struct A;\n\n", "x\npub struct A;", "[features]\n", " [features]\n", "description = \"x\"\n",
    "license=\"MIT\"\r\n", "from  'effect'\n", "import(\"@effect/x\")\n", "from\t\"solid-js\"\n", "CREATE\tTABLE x\n", "create\ntable x\n",
    "begin  immediate\n", "idempotency\n", "lease_x\n", "password\n", "PASSWORD:\n", "api-key\n", "api_key\n", "apikey\n",
    "execute(f'x')\n", "execute( f\"x\")\n", "verify = False\n", "x" * 5000 + "\nunsafe\n", "\n" * 3000 + "unsafe", "windows-msvc\n",
    "foo.exe\n", "cfg(target_os)\n", "cfg!(x, windows)\n", "x86_64-unknown-linux-gnu\n", "manylinux2014\n", "macosx_11_0_arm64\n",
    "runs-on: x\n", "--platform linux/amd64\n", "platforms: linux/arm64\n", "i386\n", "i686\n", "armv7\n", "/proc/x\n", "/sys/class\n",
    "apk  add x\n", "\"stat\", \"-f\"\n", "\"sed\",\t\"-i\"\n", "go func() {}\n", "go  func\n", "Thread(x)\n", "threading.x\n",
    "std::thread::spawn(f);\nJoinHandle\n", "listener.serve (x)\n", "accept\t(\n", "enum  ParseError {}\n", "impl Foo Error for X\n",
    "exit  3\n", "error {\n", "throws(\n", "process.argv\n", "flag.String\n", "getopt\n", "getopts\n", "ArgumentParser\n",
    "clap::Parser\n", "(commander)\n", "yargs\n", "AbortController\n", "AbortSignal\n", "KeyboardInterrupt\n",
    "#[no_mangle]\n", "#[ unsafe ( no_mangle)]\n", "static mut X: u8 = 0;\n", "from_raw_parts_mut\n", "extern \"C\" {}\n",
    "\x0b\x0cunsafe\x0b\n", "sys.platform\n", "platform.system(\n", "os.name == 'nt'\n", "os.name !=\n", "#if os(macOS)\n", "builtin.os.tag\n",
)
VARIANTS = (
    lambda t: t, lambda t: t.replace("\n", "\r\n"), lambda t: t.rstrip("\n"), lambda t: "\n" + t, lambda t: t.upper(),
    lambda t: t.lower(), lambda t: "  " + t, lambda t: t + "\n\n", lambda t: "x\r" + t, lambda t: t.replace(" ", "\t"),
)


def build() -> Path:
    override = os.environ.get("USR_HOOK_BIN")
    if override:
        return Path(override)
    target = ROOT / ".work/target-standards-native"
    result = subprocess.run(("cargo", "build", "--quiet", "--release", "--locked", "--manifest-path", str(CRATE / "Cargo.toml")),
                            env={**os.environ, "CARGO_TARGET_DIR": str(target)}, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError("usr-hook build failed:\n" + result.stderr[-4000:])
    return target / "release/usr-hook"


class Probe:
    """One scratch home whose standards link is the real one, with a uname shim that counts launcher starts."""

    def __init__(self, root: Path, binary: Path, wrapper: Path = WRAPPER) -> None:
        self.root = root
        self.binary = binary
        self.home = root / "home"
        (self.home / ".local/bin").mkdir(parents=True)
        os.symlink(wrapper, self.home / ".local/bin/standards")
        (self.home / "tmp").mkdir()
        self.shim = root / "shim"
        self.shim.mkdir()
        uname = self.shim / "uname"
        real = shutil.which("uname")
        if real is None:
            raise RuntimeError("uname is not on PATH")
        uname.write_text(f'#!/bin/sh\nif [ -n "$SPAWN_LOG" ]; then echo x >> "$SPAWN_LOG"; fi\nexec {shlex.quote(real)} "$@"\n')
        uname.chmod(0o755)
        self.counter = 0
        self.lock = threading.Lock()

    def env(self, cache: Path, log: Path | None) -> dict[str, str]:
        env = {"SYNC_XSH_CACHE": CACHE, "HOME": str(self.home), "XDG_CACHE_HOME": str(cache), "TMPDIR": str(self.home / "tmp"), "LC_ALL": "C",
               "PATH": f"{self.shim}{os.pathsep}{os.environ.get('PATH', '/usr/bin:/bin')}"}
        if log:
            env["SPAWN_LOG"] = str(log)
        return env

    def run(self, command: list[str], event: dict[str, object], name: str, shim: bool) -> tuple[bytes, int, bytes, int]:
        cache = self.root / "cache" / name
        log = self.root / "logs" / name
        log.parent.mkdir(exist_ok=True)
        process = subprocess.run(command, input=json.dumps(event).encode(), env=self.env(cache, log if shim else None),
                                 capture_output=True, cwd=ROOT, timeout=30)
        if process.returncode:
            raise AssertionError(f"{command} exited {process.returncode}: {process.stderr!r}")
        spawns = len(log.read_text().split()) if log.exists() else 0
        states = sorted(cache.glob("standards-hook/*")) if cache.exists() else []
        state = states[0].read_bytes() if states else b""
        return process.stdout, process.returncode, state, spawns

    def compare(self, event: dict[str, object]) -> tuple[bytes, int]:
        with self.lock:
            self.counter += 1
            name = f"p{self.counter}"
        event = {**event, "session_id": name}
        native = self.run([str(self.binary), "standards"], event, "n-" + name, True)
        reference = self.run([str(self.home / ".local/bin/standards"), "hook"], event, "r-" + name, False)
        if native[:3] != reference[:3]:
            raise AssertionError(f"native and reference differ for {event['tool_input']}:\n native {native[:3]}\n xsh {reference[:3]}")
        return native[0], native[3]


def announced(stdout: bytes) -> list[str]:
    if not stdout:
        return []
    text = json.loads(stdout)["hookSpecificOutput"]["additionalContext"]
    return [str(name) for name in re.findall(r"`([a-z0-9-]+)` \(", text)]


def examples() -> Iterator[tuple[str, int, str, str]]:
    for standard in sorted(STANDARDS.glob("*.md")):
        data = tomllib.loads(standard.read_text().split("+++", 2)[1])
        for index, item in enumerate(data["examples"]["match"] + data["examples"].get("skip", [])):
            path, text = (item, "") if isinstance(item, str) else (item["path"], item.get("text", ""))
            if not isinstance(path, str) or not isinstance(text, str):
                raise ValueError(f"invalid example in {standard}")
            yield standard.stem, index, path, text


def expected(files: list[Path], cwd: Path, directory: Path) -> dict[Path, list[str]]:
    selected: dict[Path, list[str]] = {file.resolve(): [] for file in files}
    for batch in batched(selected, 48, strict=False):
        result = subprocess.run([str(WRAPPER), "--dir", str(directory), "select", "--json", "--",
                                 *(str(file.relative_to(cwd)) for file in batch)], cwd=cwd, check=True,
                                env={**os.environ, "SYNC_XSH_CACHE": CACHE}, capture_output=True, timeout=30)
        for standard in json.loads(result.stdout):
            for file in {cwd / reason["file"] for reason in standard["reasons"]}:
                selected[file].append(standard["name"])
    return {file: selected[file.resolve()] for file in files}


def is_plain(path: Path) -> bool:
    data = path.read_bytes()
    return len(data) <= (1 << 20) and all(byte in PLAIN for byte in data)


def tracked() -> list[str]:
    out = subprocess.run(("git", "ls-files", "-z"), cwd=ROOT, capture_output=True, check=True).stdout
    return [name.decode() for name in out.split(b"\0") if name and (ROOT / name.decode()).is_file()]


class DifferentialTests(unittest.TestCase):
    probe: Probe
    scratch: tempfile.TemporaryDirectory[str]

    @classmethod
    def setUpClass(cls) -> None:
        base = ROOT / ".work/tmp"
        base.mkdir(parents=True, exist_ok=True)
        cls.scratch = tempfile.TemporaryDirectory(dir=base)
        root = Path(cls.scratch.name)
        (root / "logs").mkdir()
        cls.probe = Probe(root, build())
        cls.repo = root / "repo"
        (cls.repo / ".git").mkdir(parents=True)
        cls.pool = ThreadPoolExecutor(max_workers=min(8, os.cpu_count() or 2))

    @classmethod
    def tearDownClass(cls) -> None:
        cls.pool.shutdown()
        cls.scratch.cleanup()

    def edit(self, file: Path, cwd: Path) -> dict[str, object]:
        return {"hook_event_name": "PostToolUse", "cwd": str(cwd), "tool_name": "Edit", "tool_input": {"file_path": str(file)}}

    def check_files(self, files: list[Path], cwd: Path, must_stay_native: bool = True) -> int:
        def one(file: Path) -> tuple[Path, bytes, int]:
            stdout, spawns = self.probe.compare(self.edit(file, cwd))
            return file, stdout, spawns

        selections = expected(files, cwd, STANDARDS)
        fallbacks = 0
        for file, stdout, spawns in self.pool.map(one, files):
            self.assertEqual(selections[file], announced(stdout), f"{file}")
            fallbacks += spawns
            if spawns and must_stay_native:
                self.assertFalse(is_plain(file), f"{file}: printable ASCII text ran the reference")
        return fallbacks

    def write(self, name: str, text: str) -> Path:
        path = self.repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8", newline="")
        return path

    def test_every_tracked_file_selects_what_xsh_selects(self) -> None:
        files = [ROOT / name for name in tracked()]
        fallbacks = self.check_files(files, ROOT)
        print(f"\n{len(files)} tracked files, {fallbacks} reference fallbacks", file=sys.stderr)

    def test_every_standards_example_selects_what_xsh_selects(self) -> None:
        self.check_files([self.write(path, text) for _, _, path, text in examples()], self.repo)

    def test_example_text_variants_select_what_xsh_selects(self) -> None:
        files = []
        for name, index, path, text in examples():
            if text:
                for number, variant in enumerate(VARIANTS):
                    files.append(self.write(f"v{number}/{index}-{name}/{path}", variant(text)))
        self.check_files(files, self.repo)

    def test_path_and_text_matrix_selects_what_xsh_selects(self) -> None:
        files = []
        for number, text in enumerate(TEXTS):
            for index, path in enumerate(PATHS):
                if (number + index) % 3 == 0 or path in ("x.py", "a.rs", "tools/x.sh", "Cargo.toml"):
                    files.append(self.write(f"m{number}-{index}/{path}", text))
        self.check_files(files, self.repo)

    def test_paths_alone_select_what_xsh_selects(self) -> None:
        self.check_files([self.write(f"paths{index}/{path}", "x\n") for index, path in enumerate(PATHS)], self.repo)

    def test_random_texts_select_what_xsh_selects(self) -> None:
        manifest = json.loads((ROOT / "tools/standards/hook-manifest.json").read_text())
        words = sorted({word for entry in manifest["standards"] for trigger in entry["triggers"]
                        for pattern in trigger["content"] + trigger["shebang"] for word in re.findall(r"[A-Za-z_][A-Za-z0-9_]+", pattern)})
        glue = [" ", "  ", "\t", "\n", "\r\n", "\x0b", "\x0c", "(", ")", "{", "}", "[", "]", ":", "::", ".", ",", '"', "'", "-", "_", "=", "!=",
                "/", "#", "#!", "*", "0", "9", "\n#!/bin/", "pub ", "fn ", "env ", "-S "]
        generator = random.Random(20261204)
        files = []
        for number in range(700):
            pieces = []
            for _ in range(generator.randint(2, 14)):
                pieces.append(generator.choice(words if generator.random() < 0.6 else glue))
                if generator.random() < 0.7:
                    pieces.append(generator.choice(glue))
            path = generator.choice(("x.py", "a.rs", "bin/run", "Cargo.toml", "x.sh", "a.ts", "Makefile", "docs/x.txt"))
            files.append(self.write(f"fuzz{number}/{path}", "".join(pieces)))

        self.assertEqual(0, self.check_files(files, self.repo))

    def test_relative_paths_and_nested_directories(self) -> None:
        self.write("rel/a/b.py", "x = 1\n")
        for name in ("rel/a/b.py", "./rel/a/../a/b.py", "rel//a/./b.py"):
            stdout, spawns = self.probe.compare({**self.edit(self.repo / "x", self.repo), "tool_input": {"file_path": name}})
            self.assertEqual(["python"], announced(stdout))
            self.assertEqual(0, spawns)

    def test_concurrent_sessions_keep_separate_state(self) -> None:
        self.write("c.py", "x = 1\n")
        results = list(self.pool.map(lambda _: self.probe.compare(self.edit(self.repo / "c.py", self.repo)), range(32)))
        self.assertEqual([["python"]] * 32, [announced(stdout) for stdout, _ in results])
        self.assertEqual([0] * 32, [spawns for _, spawns in results])

    def test_same_session_race_leaves_a_whole_state_file(self) -> None:
        self.write("r.py", "x = 1\n")
        cache = Path(self.scratch.name) / "cache" / "race"
        event = {**self.edit(self.repo / "r.py", self.repo), "session_id": "race"}
        env = self.probe.env(cache, None)
        processes = [subprocess.Popen([str(self.probe.binary), "standards"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
                     for _ in range(16)]
        outputs = [process.communicate(json.dumps(event).encode())[0] for process in processes]
        self.assertTrue(all(process.returncode == 0 for process in processes))
        self.assertTrue(any(announced(out) == ["python"] for out in outputs))
        key = hashlib.sha256(b"race\0").hexdigest()
        self.assertEqual(b"python\n", (cache / "standards-hook" / key).read_bytes())
        self.assertEqual([key], [entry.name for entry in (cache / "standards-hook").iterdir()])


GLOBS = (
    ["*.rs"], ["**/foo"], ["a/**/b"], ["a/**"], ["/x/*.py"], ["*", "!*.md"], ["src/*/lib.rs"], ["?x?"], ["*/*"], ["**"], ["foo/"],
    ["/foo/"], ["a**b"], ["**/*.min.js", "!vendor/"], ["*.tar.gz"], ["*-x"], ["a?*"], ["**/**/x"], ["x/**/**"], ["*/**/y"], [".*"],
    ["**/.git/"], ["dir/*", "!dir/skip*", "dir/skip-not"], ["/a", "!a/b"], ["a/b/"], ["*a*b*a*"], ["**/b/**/a"], ["x/y/z"],
    ["/**/x"], ["/**"], ["**/"], ["*.py", "!test_*.py", "test_keep.py"], ["a/*/**"], ["??"], ["a.b", "!a.b/c"], ["**/lib.rs", "!/lib.rs"],
)
UNPROVEN_GLOBS = (["[ab]x"], ["[!a]x"], ["x\\*y"], ["a{b,c}"], ["caf\u00e9"], ["a+b"], ["a b"], ["a b[c]"])
CONTENTS = (
    "^x$", "^\\s*foo", "bar$", "^$", "(?i)^ABC", "a.c", "x{2,3}y", "[^a-c]d", "\\bfoo\\b", "foo\\s+bar", "\\S\\s*$", "^\\w+\\.?$",
    "(a|b)+c?d", "x\\n", "a\\sb", "\\d{2}", "(?i)\\bfoo\\B", "[a-c]+\\s+[^\\s]", "(?:ab)*$", "^#!\\s*\\S*/(env\\s+)?sh\\b", "a.*b", "a.+?b",
    "\\x41", "[\\x41-\\x43]y", "[\\s]x", "[\\w-]+$", "^ ", " $", "\\t$", "^\\t",
)
UNPROVEN_CONTENTS = ("(?s)a.b", "a*+", "\\Aa", "caf\u00e9", "(?P<n>a)b", "[]a]x")
TOKENS = ("a", "b", "c", "d", "x", "y", "foo", "bar", "ABC", "A", "1", "22", ".", "_", "-", " ", "  ", "\n", "\r\n", "\t", "\x0b", "#!/bin/sh", "env ")


def synthetic_standard(name: str, paths: list[str] | None, content: list[str] | None) -> str:
    lines = ["+++", f'name = "{name}"', 'summary = "s"', "", "[[trigger]]"]
    if paths:
        lines.append(f"paths = {json.dumps(paths)}")
    if content:
        lines.append(f"content = {json.dumps(content)}")
    lines += ["", "[examples]", 'match = ["x"]', "+++", "# T", "", "## Code", "", "- rule", ""]
    return "\n".join(lines)


class SyntheticTests(unittest.TestCase):
    """The glob and regex ports against XSH on rules that no checked-in standard uses."""

    scratch: tempfile.TemporaryDirectory[str]

    @classmethod
    def setUpClass(cls) -> None:
        base = ROOT / ".work/tmp"
        base.mkdir(parents=True, exist_ok=True)
        cls.scratch = tempfile.TemporaryDirectory(dir=base)
        cls.root = Path(cls.scratch.name)
        cls.binary = build()
        cls.pool = ThreadPoolExecutor(max_workers=min(8, os.cpu_count() or 2))

    @classmethod
    def tearDownClass(cls) -> None:
        cls.pool.shutdown()
        cls.scratch.cleanup()

    def mini(self, name: str, rules: list[tuple[list[str] | None, list[str] | None]]) -> tuple[Probe, Path]:
        mini = self.root / name
        for relative in ("tools/standards/standards.xsh", "tools/standards/help.xsh", "tools/standards/manifest.xsh",
                         "tools/sync/sync_json_text.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "dotfiles/base/.local/bin/standards"):
            (mini / relative).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / relative, mini / relative)
        directory = mini / "dotfiles/base/.agents/standards"
        directory.mkdir(parents=True)
        for index, (paths, content) in enumerate(rules):
            (directory / f"g{index:02d}.md").write_text(synthetic_standard(f"g{index:02d}", paths, content), encoding="utf-8")
        wrapper = mini / "dotfiles/base/.local/bin/standards"
        done = subprocess.run((str(wrapper), "manifest"), env={**os.environ, "SYNC_XSH_CACHE": CACHE}, capture_output=True, text=True, timeout=30)
        self.assertEqual((0, ""), (done.returncode, done.stderr))
        repo = self.root / f"{name}-repo"
        (repo / ".git").mkdir(parents=True)
        probe = Probe(self.root / f"{name}-probe", self.binary, wrapper)
        return probe, directory

    def run_probes(self, name: str, probe: Probe, directory: Path, files: list[Path]) -> int:
        def one(file: Path) -> tuple[Path, bytes, int]:
            event: dict[str, object] = {"hook_event_name": "PostToolUse", "cwd": str(file.parent), "tool_input": {"file_path": str(file)}}
            stdout, spawns = probe.compare(event)
            return file, stdout, spawns

        selections = expected(files, self.root / f"{name}-repo", directory)
        spawned = 0
        for file, stdout, spawns in self.pool.map(one, files):
            self.assertEqual(selections[file], announced(stdout), str(file))
            spawned += spawns
        return spawned

    def write(self, name: str, relative: str, text: str) -> Path:
        path = self.root / f"{name}-repo" / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8", newline="")
        return path

    def test_globs(self) -> None:
        probe, directory = self.mini("globs", [(paths, None) for paths in GLOBS])
        generator = random.Random(7)
        parts = ("a", "b", "x", "y", "z", "foo", "src", "lib.rs", "x.py", "test_keep.py", "test_a.py", "a.b", "c", ".github", "vendor",
                 "skip1", "dir", ".hidden", "a b", "a-x", "app.min.js", "f.tar.gz", "README.md", "ab", "aXb")
        names = {"/".join(generator.choice(parts) for _ in range(generator.randint(1, 5))) for _ in range(900)}
        files = []
        for name in sorted(names):
            if any(other.startswith(name + "/") for other in names):
                continue
            files.append(self.write("globs", name, "x\n"))
        files = [file for file in files if file.is_file()]
        self.assertEqual(0, self.run_probes("globs", probe, directory, files))
        self.assertGreater(len(files), 300)

    def test_contents(self) -> None:
        probe, directory = self.mini("contents", [(["*"], [pattern]) for pattern in CONTENTS])
        generator = random.Random(11)
        files = [self.write("contents", f"t{number}/f.txt", "".join(generator.choice(TOKENS) for _ in range(generator.randint(0, 10))))
                 for number in range(500)]
        self.assertEqual(0, self.run_probes("contents", probe, directory, files))

    def test_unproven_rules_run_the_reference(self) -> None:
        cases: list[tuple[str, list[tuple[list[str] | None, list[str] | None]]]] = [
            ("unproven-globs", [(paths, None) for paths in UNPROVEN_GLOBS]),
            ("unproven-contents", [(["*"], [pattern]) for pattern in UNPROVEN_CONTENTS]),
        ]
        for name, rules in cases:
            probe, directory = self.mini(name, rules)
            files = [self.write(name, f"f{number}.txt", text) for number, text in enumerate(("abc", "x\n", "ay", "ab", "A"))]
            self.assertEqual(len(files), self.run_probes(name, probe, directory, files), name)


class Manifest(unittest.TestCase):
    def test_unsupported_patterns_fail_before_writing_state_or_manifest(self) -> None:
        with tempfile.TemporaryDirectory(dir=ROOT / ".work/tmp") as scratch:
            directory = Path(scratch)
            manifest = directory / "out.json"
            rule = directory / "bad.md"
            event = {"session_id": "invalid", "hook_event_name": "PostToolUse", "tool_input": {"file_path": str(rule)}}
            for field, pattern in (("content", "(?=x)x"), ("shebang", r"(x)\1"), ("content", r"a\Z"), ("content", "a{,2}")):
                rule.write_text(synthetic_standard("bad", None, [pattern]).replace("content =", f"{field} ="))
                for args in (["manifest", "--out", str(manifest)], ["manifest", "--check"], ["hook"]):
                    with self.subTest(pattern=pattern, args=args):
                        result = subprocess.run([str(WRAPPER), "--dir", scratch, *args], input=json.dumps(event),
                                                env={**os.environ, "SYNC_XSH_CACHE": CACHE, "XDG_CACHE_HOME": scratch}, capture_output=True, text=True, timeout=30)
                        self.assertEqual(result.returncode, 2)
                        self.assertIn("bad.md", result.stderr)
                        self.assertIn(pattern, result.stderr)
                        self.assertEqual("", result.stdout)
                        self.assertFalse(manifest.exists())
                        self.assertFalse((directory / "standards-hook").exists())

    def test_unavailable_standards_remain_silent_for_hook(self) -> None:
        with tempfile.TemporaryDirectory(dir=ROOT / ".work/tmp") as empty:
            result = subprocess.run([str(WRAPPER), "--dir", empty, "hook"], input="{}",
                                    env={**os.environ, "SYNC_XSH_CACHE": CACHE}, capture_output=True, text=True, timeout=30)
            self.assertEqual((0, "", ""), (result.returncode, result.stdout, result.stderr))

    def test_manifest_matches_the_standards_directory(self) -> None:
        result = subprocess.run((str(WRAPPER), "manifest", "--check"), env={**os.environ, "SYNC_XSH_CACHE": CACHE}, capture_output=True, text=True, timeout=30)
        self.assertEqual((0, ""), (result.returncode, result.stderr))


if __name__ == "__main__":
    unittest.main()
