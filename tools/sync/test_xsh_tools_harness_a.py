"""The XSH claude, codex, devin and opencode installers over served mirror archives and fake programs, offline, replayed against fixtures recorded from Python sync."""

from __future__ import annotations

import hashlib
import io
import json
import os
import re
import stat
import subprocess
import sys
import tarfile
import unittest
import zipfile
from collections.abc import Mapping
from pathlib import Path
from typing import Any, Callable, Literal, override

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import test_integration  # noqa: E402
import xsh_prepared  # noqa: E402
from test_xsh_tools_release import PLATFORMS  # noqa: E402

MODULE = "sync_harness_tools.xsh"
MODULE_TEXT = (SOURCE / MODULE).read_text()
STAGE = re.compile(r"(?<=/)\.(codex|opencode|opencode-shim)\.\w{6,}(?:\.tmp)?|\.tmp[A-Za-z0-9_]{4,}")
SCRIPT = re.compile(r"\w+\.install\.\w+")
FILE_TYPES = '#!/bin/sh\ncase "$(head -c 4 "$2")" in MACH) echo "Mach-O 64-bit executable arm64" ;; ELF!) echo "ELF 64-bit LSB executable" ;; *) echo "POSIX shell script text executable" ;; esac\n'
MINIMAL = ("sh", "dirname", "cat", "mkdir", "mv", "rm", "ls", "env", "cksum", "printf", "uname", "date", "sleep", "tr", "head", "sed", "ln", "chmod",
           "basename", "cut", "cp", "touch")
CODEX_TARGETS = {"darwin": "aarch64-apple-darwin", "linux": "x86_64-unknown-linux-musl"}
OPENCODE_TARGETS = {"darwin": "darwin-arm64", "linux": "linux-x64"}
DEVIN_TARGETS = {"darwin": "aarch64-apple-darwin", "linux": "x86_64-unknown-linux"}
PROGRAM = b"#!/bin/sh\necho harness\n"
SHIM_TEXT = '#!/bin/sh\nexec "${HOME}/.opencode/bin/opencode" "$@"'


def constant(name: str) -> str:
    found = re.search(rf'^const {name} = "([^"]*)"', MODULE_TEXT, re.M)
    assert found is not None, name
    value = found[1]
    assert isinstance(value, str), name
    return value


MIRROR_BASE = constant("MIRROR_BASE")
DEVIN_BASE = constant("DEVIN_BASE")
CODEX_VERSION = "0.169.0"
OPENCODE_VERSION = "2.3.0"
CLAUDE_DIGEST = constant("CLAUDE_INSTALL_SHA256")
SKIPPED = (".local/share/buildlib/cache",)


def mode(entry: str) -> int:
    return int(entry.split(" ", 2)[1], 8)


def content(entry: str) -> str:
    return entry.split(" ", 2)[2].removeprefix("text:")


def pack(members: Mapping[str, bytes | None], mode: Literal["w:xz", "w:gz"] = "w:xz", executable: bool = True) -> bytes:
    """A tar of regular files (`bytes`), directories (`None`), `fifo:NAME`, `link:NAME=TARGET` and `hard:NAME=TARGET` keys."""
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode=mode) as bundle:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.mode = 0o755 if executable else 0o644
            if data is None:
                info.type, info.mode = tarfile.DIRTYPE, 0o700
                bundle.addfile(info)
            elif name.startswith("fifo:"):
                info.name, info.type = name[5:], tarfile.FIFOTYPE
                bundle.addfile(info)
            elif name.startswith(("link:", "hard:")):
                info.name, info.linkname = name[5:].split("=", 1)
                info.type = tarfile.SYMTYPE if name.startswith("link:") else tarfile.LNKTYPE
                bundle.addfile(info)
            else:
                info.size = len(data)
                bundle.addfile(info, io.BytesIO(data))
    return buffer.getvalue()


def zip_pack(members: dict[str, bytes]) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as bundle:
        for name, data in members.items():
            info = zipfile.ZipInfo(name)
            info.external_attr = 0o755 << 16
            bundle.writestr(info, data)
    return buffer.getvalue()


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


@unittest.skipUnless(test_integration.XSH, xsh_prepared.unavailable())
class XshHarnessATests(test_integration.XshHomeFixture):
    """`sync tools` for claude, codex, devin and opencode through the public launcher, checked against the fixtures in
    `tools/sync/fixtures/test_xsh_tools_harness_a`."""

    maxDiff = None

    @override
    def setUp(self) -> None:
        super().setUp()
        self.fixture = xsh_prepared.Fixture(self, self.root)
        self.fixtures: dict[str, dict[str, Any]] = {}
        self.files = self.root / "served"
        self.files.mkdir()
        self.commands = self.root / "commands.log"
        self.signing = self.root / "signing-status"
        self.current: dict[str, str] = {}
        self.case = ""
        self._script("bin/xattr", f"#!/bin/sh\nprintf 'xattr %s\\n' \"$*\" >> '{self.commands}'\nexit 1\n")
        self._script("bin/codesign", f"#!/bin/sh\nprintf 'codesign %s\\n' \"$*\" >> '{self.commands}'\n"
                                     f"[ ! -f '{self.signing}' ] || exit \"$(cat '{self.signing}')\"\n")
        self._script("bin/file", FILE_TYPES)
        self.setenv("SYNC_VERBOSE", "1")
        self.setenv("SYNC_JOBS", "1")
        self.setenv("PYTHONDONTWRITEBYTECODE", "1")
        self.setenv("SYNC_TEST_LOG", str(self.commands))
        self.use("darwin")

    def setenv(self, name: str, value: str):
        self.env[name] = self.xsh_env[name] = value

    def unsetenv(self, name: str):
        self.env.pop(name, None)
        self.xsh_env.pop(name, None)

    def use(self, platform: str):
        """Set the host identity that the launcher reads from `uname`."""
        self.platform = platform
        system, machine, self.arch = PLATFORMS[platform]
        self._script("bin/uname", f"#!/bin/sh\ncase \"$1\" in -s) echo {system} ;; -m) echo {machine} ;; *) exec /usr/bin/uname \"$@\" ;; esac\n")

    def minimal(self, *extra: str, programs: tuple[str, ...] = MINIMAL):
        """Restrict PATH to the fakes in `bin` plus a short list of system programs, without `file`."""
        tools = self.root / "minimal-bin"
        tools.mkdir(exist_ok=True)
        for name in ("uname", "codesign", "xattr"):
            if not (tools / name).exists():
                (tools / name).symlink_to(self.root / "bin" / name)
        for name in (*programs, *extra):
            for directory in ("/bin", "/usr/bin"):
                if (Path(directory) / name).exists() and not (tools / name).exists():
                    (tools / name).symlink_to(Path(directory) / name)
        self.setenv("PATH", str(tools))

    def publish(self):
        fixtures = self.root / "urls.json"
        fixtures.write_text(json.dumps(self.fixtures))
        self.setenv("SYNC_XSH_OFFLINE_URLS", str(fixtures))

    def put(self, url: str, body: bytes, **extra: object):
        path = self.files / hashlib.sha256(url.encode()).hexdigest()
        path.write_bytes(body)
        self.fixtures[url] = {"path": str(path), **extra}
        self.publish()

    def refuse(self, url: str, status: int = 404):
        self.fixtures[url] = {"status": status}
        self.publish()

    def pin(self, original: str, body: bytes):
        """Make the executor accept `body` where it pins `original`, by rewriting the digest in this test's checkout."""
        for name in (MODULE,):
            path = self.root / "tools/sync" / name
            text = path.read_text()
            assert self.current.get(original, original) in text, (name, original)
            path.write_text(text.replace(self.current.get(original, original), digest(body)))
        self.current[original] = digest(body)

    def snapshot(self) -> dict[str, str]:
        return {self.normalize(name): self.normalize(entry.replace(xsh_prepared.ROOT_TOKEN, str(self.root)))
                for name, entry in xsh_prepared.tree(self.root / "home", self.root, SKIPPED).items()}

    def owned(self, home: dict[str, str]) -> list[str]:
        return content(home[".local/state/sync/dl-owned"]).splitlines()

    def normalize(self, text: str) -> str:
        return SCRIPT.sub("<script>", STAGE.sub(lambda found: f".{found.group(1)}.<stage>" if found.group(1) else "<stage>", text))

    def observe(self, result: subprocess.CompletedProcess[str]) -> dict[str, Any]:
        commands = self.commands.read_text().splitlines() if self.commands.exists() else []
        self.commands.unlink(missing_ok=True)
        lines = result.stdout.splitlines()
        report = json.loads(self.normalize(lines[-1]))
        if report["host"] == os.uname().nodename.split(".")[0]:
            report["host"] = "<host>"
        return {"status": result.returncode, "stdout": [self.normalize(line) for line in lines[:-1]],
                "stderr": [self.normalize(line) for line in result.stderr.splitlines() if not line.startswith(("sh: ", "bash: "))],
                "report": report, "home": self.snapshot(), "commands": [self.normalize(line) for line in commands]}

    def trace(self, tools: list[str], steps) -> list[dict[str, Any]]:
        self.reset_home()
        self.fixtures.clear()
        self.publish()
        self.commands.unlink(missing_ok=True)
        self.signing.unlink(missing_ok=True)
        self.ldd("ldd (GNU libc) 2.39")
        observed = []
        for prepare, status in steps:
            prepare()
            env = self.xsh_env
            xsh_prepared.verify(env, self.root)
            result = subprocess.run(["sh", str(self.root / "sync"), "tools", *tools, "--json"], env=env, text=True, capture_output=True, timeout=120)
            self.assertNotIn("python-attempted", result.stderr)
            if status is not None:
                self.assertEqual(result.returncode, status, f"{self.case}: {result.stdout}{result.stderr}")
            observed.append(self.observe(result))
        return observed

    def compare(self, tools: list[str], steps) -> list[dict[str, Any]]:
        """Run the steps on a fresh home and check each observation against the recorded one."""
        observed = self.trace(tools, steps)
        for observation in observed:
            self.fixture.check(observation)
        return observed

    def github_release(self, repo: str, tag: str, asset: str, body: bytes, *, checksum: str | None, download: bool = True) -> str:
        url = f"https://github.com/{repo}/releases/download/{tag}/{asset}"
        entry = {"name": asset, "browser_download_url": url}
        if checksum is not None:
            entry["digest"] = f"sha256:{checksum}"
        self.put(f"https://api.github.com/repos/{repo}/releases/latest", json.dumps({"tag_name": tag, "assets": [entry]}).encode())
        if download:
            self.put(url, body)
        else:
            self.refuse(url)
        return url

    def test_latest_harness_replaces_identified_older_installs(self):
        for tool in ("codex", "opencode"):
            for recorded in (True, False):
                with self.subTest(tool=tool, recorded=recorded):
                    self.check_latest_harness(tool, recorded, "upgrade")

    def test_latest_harness_keeps_old_install_on_bad_digest(self):
        for tool in ("codex", "opencode"):
            for outcome in ("missing", "mismatch"):
                with self.subTest(tool=tool, outcome=outcome):
                    self.check_latest_harness(tool, True, outcome)

    def test_latest_harness_does_not_download_current_asset(self):
        for tool in ("codex", "opencode"):
            for recorded in (True, False):
                with self.subTest(tool=tool, recorded=recorded):
                    self.check_latest_harness(tool, recorded, "current")

    def test_plan_reports_harness_release_status(self):
        self.use("linux")
        self.switch(codex=True, opencode=True, pi=False, pi_subagent_bridge=False)
        self.setenv("DL_PROFILE", "desktop")
        state = self.home(".state")
        self.setenv("XDG_STATE_HOME", str(state))
        codex_url = "https://api.github.com/repos/openai/codex/releases/latest"
        opencode_url = "https://api.github.com/repos/anomalyco/opencode/releases/latest"
        for scenario, recorded, latest in (("update", True, "9.2.0"), ("current", False, "9.1.0"),
                                           ("offline", True, None), ("failed query", True, None)):
            with self.subTest(scenario=scenario):
                for tool, targets, prefix, url, tag in (
                    ("codex", CODEX_TARGETS, "codex-cli ", codex_url, "rust-v"),
                    ("opencode", OPENCODE_TARGETS, "", opencode_url, "v"),
                ):
                    self.write(f".local/bin/{tool}", f"#!/bin/sh\n[ \"$1\" = --version ] && echo '{prefix}9.1.0'\n"
                               if not recorded else "#!/bin/sh\nexit 1\n")
                    receipt = state / "dl" / tool
                    receipt.parent.mkdir(parents=True, exist_ok=True)
                    if recorded:
                        receipt.write_text(f"{tool}-9.1.0-{targets['linux']}\n")
                    else:
                        receipt.unlink(missing_ok=True)
                    if latest is not None:
                        self.put(url, json.dumps({"tag_name": tag + latest, "assets": []}).encode())
                    elif scenario == "failed query":
                        self.refuse(url, 503)
                    else:
                        self.fixtures.pop(url, None)
                self.publish()
                result = self.sync_with("xsh", "plan")
                detail = {"update": "installed 9.1.0, latest 9.2.0 (update available)",
                          "current": "installed 9.1.0 (current)",
                          "offline": "installed 9.1.0, latest release unknown",
                          "failed query": "installed 9.1.0, latest release unknown"}[scenario]
                for tool in ("codex", "opencode"):
                    self.assertRegex(result.stdout, rf"(?m)tool:{tool}\s+{re.escape(detail)}$")

    def check_latest_harness(self, tool: str, recorded: bool, outcome: str) -> None:
        self.use("linux")
        latest = "9.2.0"
        installed = latest if outcome == "current" else "9.1.0"
        target = (CODEX_TARGETS if tool == "codex" else OPENCODE_TARGETS)["linux"]
        launcher = f".local/bin/{tool}"
        state = f".local/state/dl/{tool}"
        old = (f".codex/packages/standalone/releases/{installed}-{target}/bin/codex"
               if tool == "codex" else ".opencode/bin/opencode")
        prefix = "codex-cli " if tool == "codex" else ""
        old_body = f"#!/bin/sh\necho {prefix}{installed}\n"
        new_body = f"#!/bin/sh\necho {prefix}{latest}\n".encode()
        if tool == "codex":
            repo, tag, asset = "openai/codex", f"rust-v{latest}", f"codex-package-{target}.tar.gz"
            members = {"codex-package.json": b"{}", "bin/codex": new_body, "bin/codex-code-mode-host": PROGRAM, "codex-path/rg": PROGRAM}
        else:
            repo, tag, asset = "anomalyco/opencode", f"v{latest}", f"opencode-{target}.tar.gz"
            members = {"opencode": new_body}
        body = pack(members, mode="w:gz")
        checksum = {"missing": None, "mismatch": "0" * 64}.get(outcome, digest(body))

        def prepare():
            binary = self.write(old, old_body)
            if tool == "codex" and not recorded:
                current = self.link(".codex/packages/standalone/current", binary.parent.parent)
                self.link(launcher, current / "bin/codex")
            elif tool == "codex" or recorded:
                self.link(launcher, binary)
            if recorded:
                self.write(state, f"{tool}-9.1.0-{target}\n", 0o644)
            self.github_release(repo, tag, asset, body, checksum=checksum, download=outcome != "current")

        status = int(outcome in ("missing", "mismatch"))
        step, = self.trace([tool], [(prepare, status)])
        if status:
            self.expect_failure(step, "no usable SHA-256" if outcome == "missing" else "checksum mismatch")
            self.assertEqual(self.home(launcher).resolve().read_text(), old_body)
            self.assertEqual(content(step["home"][state]), f"{tool}-{installed}-{target}\n")
        else:
            self.assertEqual(self.home(launcher).resolve().read_text() if tool == "codex" else self.home(old).read_text(), new_body.decode())
            self.assertTrue(self.home(launcher).is_file())
            self.assertEqual(content(step["home"][state]), f"{tool}-{latest}-{target}\n")
            if outcome == "current":
                self.assertIn(f"{tool} is current", "\n".join(step["stdout"]))

    def states(self, step: dict[str, Any]) -> list[str]:
        return [task["state"] for task in step["report"]["tasks"]]

    def details(self, step: dict[str, Any]) -> list[str]:
        return [task["detail"] for task in step["report"]["tasks"]]

    def expect_failure(self, step: dict[str, Any], *fragments: str):
        self.assertEqual(self.states(step), ["failed"])
        for fragment in fragments:
            self.assertIn(fragment, self.details(step)[0])

    def home(self, *parts: str) -> Path:
        return self.root.joinpath("home", *parts)

    def write(self, relative: str, text: str | bytes = "", mode: int = 0o755) -> Path:
        path = self.home(relative)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(text if isinstance(text, bytes) else text.encode())
        path.chmod(mode)
        return path

    def link(self, relative: str, target: str | Path) -> Path:
        path = self.home(relative)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.symlink_to(target)
        return path

    def ldd(self, text: str):
        self._script("bin/ldd", f"#!/bin/sh\nprintf '%s\\n' '{text}' >&2\n")

    def test_pinned_digests_and_versions_match_python(self):
        pins = {"claude": CLAUDE_DIGEST, "mirror_base": MIRROR_BASE, "devin_base": DEVIN_BASE, "shim": SHIM_TEXT}
        self.fixture.check(pins)
        self.assertEqual(pins["shim"], SHIM_TEXT)
        self.assertIn(r'f"#!/bin/sh\nexec \"${{HOME}}/.opencode/bin/opencode\" \"$@\""', MODULE_TEXT)

    claude_script = (
        '#!/bin/bash\n{{ printf "script %s\\n" "$*"; printf "base %s\\n" "$(basename "$0" | cut -d. -f1-2)"; printf "home %s\\n" "$HOME"; '
        'printf "path %s\\n" "$PATH"; }} >> "$SYNC_TEST_LOG"\n{body}\n')

    def claude(self, body: str | None = None, *, member: str = "install.sh", pinned: bool = True, serve: bool = True) -> bytes:
        """Serve the mirror's claude installer running `body` (by default a native-style install under HOME)."""
        if body is None:
            body = ('mkdir -p "$HOME/.local/share/claude/versions" "$HOME/.local/bin"\nprintf "#!/bin/sh\\necho claude\\n" > "$HOME/.local/share/claude/versions/2.0.0"\n'
                    'chmod 755 "$HOME/.local/share/claude/versions/2.0.0"\nln -sf "$HOME/.local/share/claude/versions/2.0.0" "$HOME/.local/bin/claude"')
        archive = pack({member: self.claude_script.format(body=body).encode(), **({} if pinned else {"unpinned": b"x"})})
        if pinned:
            self.pin(CLAUDE_DIGEST, archive)
        if serve:
            self.put(f"{MIRROR_BASE}/claude-install.tar.xz", archive)
        return archive

    def test_claude_install_repeat_and_legacy_reinstall_match_python(self):
        self.use("darwin")
        versions = ".local/share/claude/versions"

        def legacy_link():
            self.home(".local/bin/claude").unlink()
            self.write(f"{versions}/1.0.0", PROGRAM)
            self.link(".local/bin/claude", self.home(versions, "1.0.0"))
            self.write(".local/state/dl/claude", "claude-1.0.0\n", 0o644)

        def legacy_binary():
            self.home(".local/bin/claude").unlink()
            self.write(".local/bin/claude", b"MACH-binary")
            self.write(".local/state/dl/claude", "stale\n", 0o644)

        def own_binary():
            self.home(".local/bin/claude").unlink()
            self.write(".local/bin/claude", b"#!/bin/sh\n")
            self.write(".local/state/dl/claude", "kept\n", 0o644)

        def foreign_link():
            self.home(".local/bin/claude").unlink()
            self.write("elsewhere/claude", PROGRAM)
            self.link(".local/bin/claude", self.home("elsewhere/claude"))
            self.write(".local/state/dl/claude", "claude-1.0.0\n", 0o644)

        steps = self.compare(["claude"], [(self.claude, 0), (lambda: None, 0), (legacy_link, 0), (legacy_binary, 0), (own_binary, 0), (foreign_link, 0)])
        self.assertEqual(steps[5]["stdout"], ["· claude is installed"])
        launcher = f"{self.root}/home/.local/bin/claude"
        self.assertEqual(self.states(steps[0]), ["applied"])
        self.assertEqual(steps[0]["stdout"][0], "↓ Installing Claude Code with the native installer ...")
        self.assertEqual(steps[0]["stdout"][-1], f"✓ Installed Claude Code ({launcher})")
        self.assertEqual(steps[0]["commands"][:2], ["script latest", "base claude.install"])
        self.assertTrue(steps[0]["commands"][3].startswith(f"path {self.root}/home/.local/bin:"))
        self.assertEqual(steps[1]["stdout"], ["· claude is installed"])
        self.assertEqual(steps[1]["commands"], [])
        for index in (2, 3):
            self.assertEqual(steps[index]["stdout"][0], "↓ Installing Claude Code with the native installer ...", index)
            self.assertNotIn(".local/state/dl/claude", steps[index]["home"], index)
        self.assertEqual(steps[4]["stdout"], ["· claude is installed"])
        self.assertTrue(steps[4]["home"][".local/state/dl/claude"].startswith("file "))
        owned = self.owned(steps[0]["home"])
        self.assertEqual(owned, [f"E\t{self.root}/home/.local/bin", f"E\t{self.root}/home/.local/state/dl", f"F\t{launcher}",
                                 f"F\t{self.root}/home/{versions}/2.0.0"])

    def test_claude_ownership_of_a_link_target_matches_python(self):
        self.use("linux")
        home = self.root / "home"
        def linked(target: str, launcher: str = "ln -sf") -> str:
            return f'mkdir -p "$(dirname {target})"; printf "#!/bin/sh\\n" > {target}; chmod 755 {target}; {launcher} {target} "$HOME/.local/bin/claude"'

        cases = {
            "versions": linked(f"{home}/.local/share/claude/versions/9"),
            "claude home": linked(f"{home}/.claude/local/claude"),
            "relative": 'mkdir -p "$HOME/.local/share/claude/versions"; printf x > "$HOME/.local/share/claude/versions/9"; chmod 755 "$HOME/.local/share/claude/versions/9"; ln -sf ../share/claude/versions/9 "$HOME/.local/bin/claude"',
            "outside": linked(f"{home}/elsewhere/claude"),
            "traversal": f'mkdir -p {home}/elsewhere {home}/.claude; printf x > {home}/elsewhere/claude; chmod 755 {home}/elsewhere/claude; ln -sf {home}/.claude/../elsewhere/claude "$HOME/.local/bin/claude"',
            "regular": 'printf "#!/bin/sh\\n" > "$HOME/.local/bin/claude"; chmod 755 "$HOME/.local/bin/claude"',
        }
        for name, body in cases.items():
            self.case = name
            steps = self.compare(["claude"], [(lambda body=body: self.claude(f'mkdir -p "$HOME/.local/bin"\n{body}'), 0)])
            self.assertEqual(self.states(steps[0]), ["applied"], name)
            owned = self.owned(steps[0]["home"])
            expected = {"versions": 2, "claude home": 2}.get(name, 1)
            self.assertEqual(len([line for line in owned if not line.startswith("E\t")]), expected, (name, owned))

    def test_claude_installer_failures_match_python(self):
        launcher = f"{self.root}/home/.local/bin/claude"
        url = f"{MIRROR_BASE}/claude-install.tar.xz"
        cases = {
            "unavailable": (lambda: None, "the mirror installer is unavailable"),
            "refused": (lambda: self.refuse(url), "the mirror installer is unavailable"),
            "digest": (lambda: self.claude(pinned=False), "the mirror installer checksum mismatch"),
            "member": (lambda: self.claude(member="./install.sh"), "the mirror installer archive is missing install.sh"),
            "failure": (lambda: self.claude('printf "partial output"; echo failing >&2; exit 3'), "official installer failed"),
            "nothing": (lambda: self.claude("true"), f"official installer did not install {launcher}"),
        }
        for name, (prepare, reason) in cases.items():
            self.case = name
            steps = self.compare(["claude"], [(prepare, 1)])
            self.expect_failure(steps[0], f"RuntimeError: install claude skipped: {reason}")
            self.assertEqual(steps[0]["stderr"][-1], f"✗ Skipping claude: {reason}", name)
            self.assertNotIn(".local/bin/claude", steps[0]["home"], name)
        failed = self.compare(["claude"], [(cases["failure"][0], 1)])
        self.assertEqual(failed[0]["stderr"], ["partial outputfailing", "✗ Skipping claude: official installer failed"])

    def test_claude_without_bash_fails_like_python(self):
        self.minimal(programs=tuple(name for name in MINIMAL if name != "sh") + ("sh",))
        steps = self.compare(["claude"], [(self.claude, 1)])
        self.expect_failure(steps[0], "FileNotFoundError: [Errno 2] No such file or directory: 'bash'")

    def test_a_missing_file_command_warns_about_kept_launchers_like_python(self):
        self.minimal("bash")

        def kept(tool: str):
            def prepare():
                self.write(f".local/bin/{tool}", b"#!/bin/sh\n")
                self.write(f".local/state/dl/{tool}", "recorded\n", 0o644)
            return prepare

        for tool, label in (("claude", "Claude"), ("opencode", "OpenCode")):
            steps = self.compare([tool], [(kept(tool), 0)])
            self.assertEqual(steps[0]["stderr"], [f"! Warning: file is required to identify the existing {label} launcher; keeping it"])
            self.assertEqual(steps[0]["stdout"], [f"· {tool} is installed"])

    def codex(self, members: dict[str, bytes | None] | None = None, *, pinned: bool = True, body: bytes | None = None, serve: bool = True) -> str:
        """Serve a Codex GitHub release for this platform and return its asset URL."""
        target = CODEX_TARGETS[self.platform]
        content = {"codex-package.json": b"{}", "bin/codex": PROGRAM, "bin/codex-code-mode-host": PROGRAM, "codex-path/rg": PROGRAM} if members is None else members
        archive = pack(content, mode="w:gz") if body is None else body
        return self.github_release("openai/codex", f"rust-v{CODEX_VERSION}", f"codex-package-{target}.tar.gz", archive,
                                   checksum=digest(archive) if pinned else "0" * 64, download=serve)

    def test_codex_install_repeat_and_legacy_reinstall_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.codex_install_repeat_and_legacy_reinstall_match_python_on(platform)

    def codex_install_repeat_and_legacy_reinstall_match_python_on(self, platform: str):
        self.use(platform)
        target = CODEX_TARGETS[platform]
        release = f".codex/packages/standalone/releases/{CODEX_VERSION}-{target}"

        def explicit_dirs():
            self.codex({"codex-package.json": b"{}", "bin/": None, "bin/codex": PROGRAM, "bin/codex-code-mode-host": PROGRAM,
                        "codex-path/rg": PROGRAM, "hard:codex-path/rg2=codex-path/rg": b"", "link:bin/alias=codex": b"", "share/note": b"x"})

        def legacy():
            for name in ("codex", "codex-code-mode-host"):
                self.home(f".local/bin/{name}").unlink(missing_ok=True)
            shutil_rmtree(self.home(".codex"))
            self.write(".local/share/codex/current/bin/codex", PROGRAM)
            self.link(".local/bin/codex", self.home(".local/share/codex/current/bin/codex"))
            self.write(".local/state/dl/codex", "codex-0.1.0\n", 0o644)
            self.codex()

        def legacy_with_current_record():
            legacy()
            self.write(".local/state/dl/codex", f"codex-{CODEX_VERSION}-{target}\n", 0o644)
            shutil_rmtree(self.home(release))

        steps = self.compare(["codex"], [(explicit_dirs, 0), (lambda: None, 0), (legacy, 0), (legacy_with_current_record, 0)])
        self.assertEqual(steps[3]["stdout"], [f"✓ Installed {self.root}/home/.local/bin/codex"])
        self.assertEqual(self.states(steps[0]), ["applied"])
        self.assertEqual(steps[0]["stdout"], [f"✓ Installed {self.root}/home/.local/bin/codex"])
        self.assertEqual(steps[1]["stdout"], [f"· codex is current ({CODEX_VERSION})"])
        home = steps[0]["home"]
        self.assertEqual(home[".local/bin/codex"], f"link {self.root}/home/{release}/bin/codex")
        self.assertEqual(".local/bin/codex-code-mode-host" in home, platform == "darwin")
        self.assertEqual(home[f"{release}/bin"], "dir 755")
        self.assertEqual(home[release], "dir 700")
        self.assertEqual(mode(home[f"{release}/codex-path/rg2"]), 0o755)
        self.assertEqual(home[f"{release}/bin/alias"], "link codex")
        self.assertEqual(content(home[".local/state/dl/codex"]), f"codex-{CODEX_VERSION}-{target}\n")
        self.assertEqual(steps[2]["stdout"], [f"✓ Installed {self.root}/home/.local/bin/codex"])

    def test_current_codex_keeps_its_record(self):
        self.use("darwin")
        target = CODEX_TARGETS["darwin"]
        release = self.root / f"home/.codex/packages/standalone/releases/{CODEX_VERSION}-{target}"

        def installed():
            self.codex()
            self.write(f".codex/packages/standalone/releases/{CODEX_VERSION}-{target}/bin/codex", PROGRAM)
            self.link(".local/bin/codex", release / "bin/codex")
            self.write(".local/state/dl/codex", f"codex-{CODEX_VERSION}-{target}\n", 0o644)
            self.write(".local/bin/other", PROGRAM)

        def vanished():
            self.home(".local/bin/codex").unlink()
            self.link(".local/bin/codex", self.home(".nowhere"))

        steps = self.compare(["codex"], [(installed, 0), (vanished, 1)])
        self.assertEqual(steps[0]["stdout"], [f"· codex is current ({CODEX_VERSION})"])
        self.expect_failure(steps[1], f"{release} already exists")

    def linked_directory(self):
        self.home("elsewhere").mkdir(parents=True)
        self.link(".local/bin/codex", self.home("elsewhere"))
        self.codex()

    def test_a_symlinked_directory_launcher_is_replaced_like_python(self):
        self.use("linux")
        steps = self.compare(["codex"], [(self.linked_directory, 0)])
        self.assertEqual(self.states(steps[0]), ["applied"])
        self.assertTrue(steps[0]["home"][".local/bin/codex"].startswith("link "))

    def test_codex_refusals_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.codex_refusals_match_python_on(platform)

    def codex_refusals_match_python_on(self, platform: str):
        self.use(platform)
        target = CODEX_TARGETS[platform]
        asset = f"codex-package-{target}.tar.gz"
        releases = self.root / "home/.codex/packages/standalone/releases"

        def directory():
            self.home(".local/bin/codex/inner").mkdir(parents=True)
            self.codex()

        def not_a_directory():
            self.write(".codex/packages/standalone/releases", "file")
            self.codex()

        def symlinked():
            self.home(".codex/packages/standalone").mkdir(parents=True)
            self.link(".codex/packages/standalone/releases", self.root)
            self.codex()

        def existing():
            self.home(f".codex/packages/standalone/releases/{CODEX_VERSION}-{target}").mkdir(parents=True)
            self.codex()

        def broken_link():
            self.home(".codex/packages/standalone/releases").mkdir(parents=True)
            self.link(f".codex/packages/standalone/releases/{CODEX_VERSION}-{target}", self.home("nowhere"))
            self.codex()

        required = {"codex-package.json": b"{}", "bin/codex": PROGRAM, "bin/codex-code-mode-host": PROGRAM, "codex-path/rg": PROGRAM}
        cases = {
            "directory": (directory, f"{self.root}/home/.local/bin/codex is a directory"),
            "not a directory": (not_a_directory, f"{releases} is not a directory"),
            "symlinked releases": (symlinked, f"{releases} is not a directory"),
            "existing release": (existing, f"{releases}/{CODEX_VERSION}-{target} already exists"),
            "dangling release": (broken_link, f"{releases}/{CODEX_VERSION}-{target} already exists"),
            "metadata unavailable": (lambda: None, "could not resolve the latest GitHub release"),
            "unavailable": (lambda: self.codex(serve=False), f"{asset} download failed"),
            "refused": (lambda: self.refuse(self.codex(), 500), f"{asset} download failed"),
            "digest": (lambda: self.codex(pinned=False), f"{asset} checksum mismatch"),
            "traversal": (lambda: self.codex({**required, "../escape": b"x"}), f"{asset} contains an invalid path"),
            "absolute": (lambda: self.codex({**required, "/abs": b"x"}), f"{asset} contains an invalid path"),
            "not tar": (lambda: self.codex(body=b"not an archive"), f"{asset} contains an invalid path"),
            "fifo first": (lambda: self.codex({"fifo:pipe": b"", **required}), f"{asset} could not be extracted"),
            "absolute link": (lambda: self.codex({"link:bin/evil=/etc/passwd": b"", **required}), f"{asset} could not be extracted"),
            "escaping link": (lambda: self.codex({"link:bin/evil=../../../x": b"", **required}), f"{asset} could not be extracted"),
        }
        for tail in required:
            cases[f"without {tail}"] = ((lambda tail=tail: self.codex({key: value for key, value in required.items() if key != tail})),
                                        f"{asset} is missing required package files")
        cases["package is a directory"] = (lambda: self.codex({**{k: v for k, v in required.items() if k != "codex-package.json"}, "codex-package.json/": None}),
                                           f"{asset} is missing required package files")
        for name, (prepare, reason) in cases.items():
            self.case = name
            steps = self.compare(["codex"], [(prepare, 1)])
            self.expect_failure(steps[0], f"RuntimeError: install codex skipped: {reason}")
            self.assertEqual(steps[0]["stderr"], [f"✗ Skipping codex: {reason}"], (platform, name))
            self.assertNotIn(".local/state/dl/codex", steps[0]["home"], (platform, name))
        extracted = self.compare(["codex"], [(cases["fifo first"][0], 1)])
        self.assertTrue(any(key.endswith("/.codex.<stage>") for key in extracted[0]["home"]), extracted[0]["home"].keys())

    def test_codex_follows_a_custom_home(self):
        self.use("darwin")
        custom = self.root / "custom-codex"
        target = CODEX_TARGETS["darwin"]

        def fresh():
            shutil_rmtree(custom)
            self.codex()

        self.setenv("CODEX_HOME", str(custom))
        steps = self.compare(["codex"], [(fresh, 0)])
        self.assertEqual(steps[0]["home"][".local/bin/codex"], f"link {custom}/packages/standalone/releases/{CODEX_VERSION}-{target}/bin/codex")
        self.assertNotIn(".codex", steps[0]["home"])
        self.setenv("CODEX_HOME", "")
        steps = self.compare(["codex"], [(self.codex, 0)])
        self.assertIn(f".codex/packages/standalone/releases/{CODEX_VERSION}-{target}", steps[0]["home"])

    def devin(self, *, version: str = "1.2.3", sha: str | None = None, url: str | None = None, members: dict[str, Any] | None = None,
              fmt: str = "tar.gz", manifest: Any = None, body: bytes | None = None, serve: bool = True) -> bytes:
        """Serve devin's manifest and release archive for this platform."""
        target = DEVIN_TARGETS[self.platform]
        content = {"bin/devin": PROGRAM, "lib/x": b"x"} if members is None else members
        archive = (body if body is not None else zip_pack(content) if fmt == "zip" else pack(content, "w:gz"))
        location = url or f"https://static.devin.ai/cli/{version}/devin-{target}.{fmt}"
        document = manifest if manifest is not None else {"version": version, "platforms": {target: {"url": location, "sha256": sha or digest(archive)}}}
        self.put(f"{DEVIN_BASE}/current/manifest.json", document if isinstance(document, bytes) else json.dumps(document).encode())
        if serve:
            self.put(location, archive)
        return archive

    def test_devin_install_upgrade_and_reuse_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.devin_install_upgrade_and_reuse_match_python_on(platform)

    def devin_install_upgrade_and_reuse_match_python_on(self, platform: str):
        self.use(platform)
        target = DEVIN_TARGETS[platform]
        versions = ".local/share/devin/cli/_versions"
        launcher = f"{self.root}/home/.local/bin/devin"

        def upgrade():
            self.devin(version="1.2.4", fmt="zip")

        def downgrade_to_existing():
            self.devin(version="1.2.3")

        def stale_state():
            self.home(".local/state/dl/devin").write_text("stale\n")
            self.devin(version="1.2.3")

        steps = self.compare(["devin"], [(self.devin, 0), (self.devin, 0), (upgrade, 0), (downgrade_to_existing, 0), (stale_state, 0)])
        self.assertEqual(self.states(steps[0]), ["applied"])
        self.assertEqual(steps[0]["stdout"], ["↓ Downloading devin 1.2.3 ...", f"✓ Installed {launcher}"])
        self.assertEqual(steps[1]["stdout"], ["· devin is current (1.2.3)"])
        self.assertEqual(steps[2]["stdout"], ["↓ Downloading devin 1.2.4 ...", f"✓ Installed {launcher}"])
        self.assertEqual(steps[3]["stdout"], [f"✓ Installed {launcher}"])
        self.assertEqual(steps[4]["stdout"], [f"✓ Installed {launcher}"])
        home = steps[0]["home"]
        self.assertEqual(home[".local/bin/devin"], f"link {self.root}/home/{versions}/current/bin/devin")
        self.assertEqual(home[f"{versions}/current"], f"link {self.root}/home/{versions}/1.2.3")
        self.assertEqual(home[f"{versions}/1.2.3/distribution"], "file 644 text:curl-bash\n")
        self.assertEqual(mode(home[f"{versions}/1.2.3/bin/devin"]), 0o755)
        self.assertEqual(home[f"{versions}/1.2.3"], "dir 700")
        self.assertEqual(content(home[".local/state/dl/devin"]), f"devin-1.2.3-{target}\n")
        self.assertEqual(steps[3]["home"][f"{versions}/current"], f"link {self.root}/home/{versions}/1.2.3")

    @unittest.skipUnless(sys.platform == "linux", "requires Linux set-group-ID inheritance")
    def test_codex_and_devin_keep_the_set_group_id_bit_their_home_passes_down_like_python(self):
        """On an adduser home (2755) the release directories keep the inherited bit, so modes and fingerprints match and the executor takes over."""
        self.use("linux")
        self.setgid_home()
        release = f".codex/packages/standalone/releases/{CODEX_VERSION}-{CODEX_TARGETS['linux']}"
        versions = ".local/share/devin/cli/_versions"

        def fresh():
            self.codex({"codex-package.json": b"{}", "bin/": None, "bin/codex": PROGRAM, "bin/codex-code-mode-host": PROGRAM,
                        "codex-path/rg": PROGRAM, "share/doc/note": b"x"})
            self.devin()

        self.compare(["codex", "devin"], [(fresh, 0)])
        home = self.root / "home"
        directories = (release, f"{release}/bin", f"{release}/share/doc", f"{versions}/1.2.3", f"{versions}/1.2.3/lib")
        modes = {name: oct(stat.S_IMODE((home / name).stat().st_mode)) for name in directories}
        self.fixture.check(modes)
        self.assertEqual(modes, dict(zip(directories, map(oct, (0o2700, 0o2755, 0o2755, 0o2700, 0o2755)))))
        self.devin(version="1.2.4")
        upgraded = self.trace_more(["codex", "devin"], 0)
        self.fixture.check(upgraded)
        self.assertEqual(upgraded["stdout"], [f"· codex is current ({CODEX_VERSION})", "↓ Downloading devin 1.2.4 ...",
                                              f"✓ Installed {self.root}/home/.local/bin/devin"])
        self.devin(version="1.2.3")
        downgraded = self.trace_more(["devin"], 0)
        self.fixture.check(downgraded)
        self.assertEqual(downgraded["stdout"], [f"✓ Installed {self.root}/home/.local/bin/devin"])
        uninstall = self.sync_with("xsh", "uninstall")
        left = [name for name in self.snapshot() if name.startswith((f"{release}", f"{versions}/1.2."))]
        self.fixture.check(left)
        self.assertEqual(left, [], uninstall.stdout)

    def trace_more(self, tools: list[str], status: int) -> dict[str, Any]:
        """Run one more `sync tools` step on the current home, as `trace` runs each step."""
        return self.observe(self.sync_with("xsh", "tools", *tools, "--json", status=status))

    def test_devin_relative_current_and_foreign_links_match_python(self):
        self.use("darwin")
        versions = ".local/share/devin/cli/_versions"
        launcher = f"{self.root}/home/.local/bin/devin"

        def relative_current():
            self.devin()
            self.write(f"{versions}/1.2.3/bin/devin", PROGRAM)
            self.link(f"{versions}/current", "1.2.3")
            self.link(".local/bin/devin", self.home(versions, "current/bin/devin"))
            self.write(".local/state/dl/devin", f"devin-1.2.3-{DEVIN_TARGETS['darwin']}\n", 0o644)

        def managed_elsewhere():
            self.devin()
            self.write(f"{versions}/0.9/bin/devin", PROGRAM)
            self.link(".local/bin/devin", self.home(versions, "0.9/bin/devin"))

        def unmanaged_link():
            self.devin()
            self.write("elsewhere/devin", PROGRAM)
            self.link(".local/bin/devin", self.home("elsewhere/devin"))

        def dangling_into_versions():
            self.devin()
            self.link(".local/bin/devin", self.home(versions, "gone/bin/devin"))

        def regular():
            self.devin()
            self.write(".local/bin/devin", PROGRAM)

        def current_outside():
            self.devin()
            self.write(f"{versions}/x", "")
            self.link(f"{versions}/current", self.home("elsewhere"))

        def current_relative_outside():
            self.devin()
            self.write(f"{versions}/x", "")
            self.link(f"{versions}/current", "../escape")

        def current_without_binary():
            relative_current()
            self.home(versions, "1.2.3/bin/devin").unlink()

        def versions_file():
            self.devin()
            self.write(".local/share/devin/cli/_versions", "file")

        def versions_link():
            self.devin()
            self.home(".local/share/devin/cli").mkdir(parents=True)
            self.link(".local/share/devin/cli/_versions", self.root)

        def existing_empty():
            self.devin()
            self.home(versions, "1.2.3").mkdir(parents=True)

        def existing_link():
            self.devin()
            self.home(versions).mkdir(parents=True)
            self.link(f"{versions}/1.2.3", self.root)

        current = self.compare(["devin"], [(relative_current, 0)])
        self.assertEqual(self.states(current[0]), ["current"])
        self.assertEqual(current[0]["stdout"], ["· devin is current (1.2.3)"])
        self.assertEqual(self.states(self.compare(["devin"], [(managed_elsewhere, 0)])[0]), ["applied"])
        cases = {
            "current without binary": (current_without_binary, f"{self.root}/home/{versions}/1.2.3 already exists"),
            "unmanaged link": (unmanaged_link, f"{launcher} is not a dl-managed symlink"),
            "dangling link": (dangling_into_versions, None),
            "regular launcher": (regular, f"{launcher} is not a dl-managed symlink"),
            "current outside": (current_outside, f"{self.root}/home/{versions}/current points outside the versions directory"),
            "current relative outside": (current_relative_outside, f"{self.root}/home/{versions}/current points outside the versions directory"),
            "versions file": (versions_file, f"{self.root}/home/{versions} is not a directory"),
            "versions link": (versions_link, f"{self.root}/home/{versions} is not a directory"),
            "existing empty": (existing_empty, f"{self.root}/home/{versions}/1.2.3 already exists"),
            "existing link": (existing_link, f"{self.root}/home/{versions}/1.2.3 already exists"),
        }
        for name, (prepare, reason) in cases.items():
            self.case = name
            steps = self.compare(["devin"], [(prepare, 0 if reason is None else 1)])
            if reason is not None:
                self.expect_failure(steps[0], f"RuntimeError: install devin skipped: {reason}")

    def test_devin_manifest_and_download_failures_match_python(self):
        self.use("darwin")
        target = DEVIN_TARGETS["darwin"]
        url = f"{DEVIN_BASE}/current/manifest.json"
        location = f"https://static.devin.ai/cli/1.2.3/devin-{target}.tar.gz"
        entry = {"url": location, "sha256": "a" * 64}
        no_entry = f"release manifest has no {target} entry"
        cases: dict[str, tuple[Callable[[], Any], str]] = {
            "absent": (lambda: None, "release manifest download failed"),
            "refused": (lambda: self.refuse(url, 500), "release manifest download failed"),
            "not json": (lambda: self.devin(manifest=b"not json"), "release manifest download failed"),
            "empty": (lambda: self.devin(manifest=b""), "release manifest download failed"),
            "list": (lambda: self.devin(manifest=[1]), no_entry),
            "string": (lambda: self.devin(manifest="x"), no_entry),
            "no platforms": (lambda: self.devin(manifest={"version": "1"}), no_entry),
            "other platform": (lambda: self.devin(manifest={"version": "1", "platforms": {"x": entry}}), no_entry),
            "entry list": (lambda: self.devin(manifest={"version": "1", "platforms": {target: []}}), no_entry),
            "no version": (lambda: self.devin(manifest={"platforms": {target: entry}}), no_entry),
            "empty version": (lambda: self.devin(manifest={"version": "", "platforms": {target: entry}}), no_entry),
            "numeric version": (lambda: self.devin(manifest={"version": 1, "platforms": {target: entry}}), no_entry),
            "no url": (lambda: self.devin(manifest={"version": "1", "platforms": {target: {"sha256": "a" * 64}}}), no_entry),
            "empty url": (lambda: self.devin(manifest={"version": "1", "platforms": {target: {"url": "", "sha256": "a" * 64}}}), no_entry),
            "no sha": (lambda: self.devin(manifest={"version": "1", "platforms": {target: {"url": location}}}), no_entry),
            "short sha": (lambda: self.devin(manifest={"version": "1", "platforms": {target: {"url": location, "sha256": "a" * 63}}}), no_entry),
            "long sha": (lambda: self.devin(manifest={"version": "1", "platforms": {target: {"url": location, "sha256": "a" * 65}}}), no_entry),
            "download": (lambda: self.devin(serve=False), "release download failed"),
            "digest": (lambda: self.devin(sha="b" * 64), "release checksum mismatch"),
            "not an archive": (lambda: self.devin(body=b"not an archive"), "release archive could not be extracted"),
            "no binary": (lambda: self.devin(members={"lib/x": b"x"}), "release archive could not be extracted"),
            "unsafe member": (lambda: self.devin(members={"bin/devin": PROGRAM, "../x": b"x"}), "release archive could not be extracted"),
            "absolute link": (lambda: self.devin(members={"bin/devin": PROGRAM, "link:bin/x=/etc": b""}), "release archive could not be extracted"),
        }
        for name, (prepare, reason) in cases.items():
            self.case = name
            steps = self.compare(["devin"], [(prepare, 1)])
            self.expect_failure(steps[0], f"RuntimeError: install devin skipped: {reason}")
            self.assertEqual(steps[0]["stderr"], [f"✗ Skipping devin: {reason}"], name)
            self.assertNotIn(".local/state/dl/devin", steps[0]["home"], name)

    def test_devin_manifest_crashes_match_python(self):
        self.use("darwin")
        target = DEVIN_TARGETS["darwin"]
        location = f"https://static.devin.ai/cli/1.2.3/devin-{target}.tar.gz"
        cases = {
            "list platforms": ({"version": "1", "platforms": []}, "AttributeError: 'list' object has no attribute 'get'"),
            "string platforms": ({"version": "1", "platforms": "x"}, "AttributeError: 'str' object has no attribute 'get'"),
            "null platforms": ({"version": "1", "platforms": None}, "AttributeError: 'NoneType' object has no attribute 'get'"),
            "number platforms": ({"version": "1", "platforms": 7}, "AttributeError: 'int' object has no attribute 'get'"),
            "float platforms": ({"version": "1", "platforms": 1.5}, "AttributeError: 'float' object has no attribute 'get'"),
            "bool platforms": ({"version": "1", "platforms": True}, "AttributeError: 'bool' object has no attribute 'get'"),
            "numeric sha": ({"version": "1", "platforms": {target: {"url": location, "sha256": 7}}}, "TypeError: object of type 'int' has no len()"),
            "null sha": ({"version": "1", "platforms": {target: {"url": location, "sha256": None}}}, "TypeError: object of type 'NoneType' has no len()"),
        }
        for name, (manifest, message) in cases.items():
            self.case = name
            steps = self.compare(["devin"], [(lambda manifest=manifest: self.devin(manifest=manifest), 1)])
            self.assertEqual(self.details(steps[0]), [message], name)
            self.assertEqual(steps[0]["stderr"], [], name)

    def opencode(self, content: bytes | None = PROGRAM, *, pinned: bool = True, body: bytes | None = None, suffix: str = "", member: str = "opencode",
                 serve: bool = True) -> str:
        """Serve an OpenCode GitHub release for this platform and return its asset URL."""
        target = OPENCODE_TARGETS[self.platform] + suffix
        zipped = self.platform == "darwin"
        extension = "zip" if zipped else "tar.gz"
        members = {member: content or b""}
        archive = body if body is not None else zip_pack(members) if zipped else pack(members, mode="w:gz")
        return self.github_release("anomalyco/opencode", f"v{OPENCODE_VERSION}", f"opencode-{target}.{extension}", archive,
                                   checksum=digest(archive) if pinned else "0" * 64, download=serve)

    def test_opencode_install_repeat_and_upgrade_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.opencode_install_repeat_and_upgrade_match_python_on(platform)

    def opencode_install_repeat_and_upgrade_match_python_on(self, platform: str):
        self.use(platform)
        target = OPENCODE_TARGETS[platform]
        launcher = f"{self.root}/home/.local/bin/opencode"

        def fresh():
            self.opencode()

        def drifted_shim():
            self.home(".local/bin/opencode").write_text("#!/bin/sh\nexec something-else\n")
            self.opencode()

        def link_launcher():
            self.home(".local/bin/opencode").unlink()
            self.link(".local/bin/opencode", self.home(".opencode/bin/opencode"))
            self.opencode()

        def newer():
            self.opencode(b"#!/bin/sh\necho newer\n")

        steps = self.compare(["opencode"], [(fresh, 0), (fresh, 0), (drifted_shim, 0), (link_launcher, 0), (newer, 0)])
        self.assertEqual(self.states(steps[0]), ["applied"])
        self.assertEqual(steps[0]["stdout"], ["↓ Downloading opencode ...", f"✓ Installed {launcher}"])
        home = steps[0]["home"]
        self.assertEqual(home[".local/bin/opencode"], f"file 755 text:{SHIM_TEXT}\n")
        self.assertEqual(home[".opencode/bin/opencode"], f"file 711 text:{PROGRAM.decode()}")
        self.assertEqual(content(home[".local/state/dl/opencode"]), f"opencode-{OPENCODE_VERSION}-{target}\n")
        self.assertEqual(steps[1]["stdout"], ["· opencode is current"])
        self.assertEqual(steps[1]["home"], home)
        self.assertEqual(steps[2]["stdout"], ["· opencode is installed"])
        self.assertNotEqual(steps[2]["home"][".local/bin/opencode"], home[".local/bin/opencode"])
        self.assertEqual(steps[3]["stdout"], ["· opencode is current"])
        self.assertEqual(steps[3]["home"][".local/bin/opencode"], home[".local/bin/opencode"])
        self.assertEqual(steps[4]["stdout"], ["· opencode is current"])
        self.assertEqual(steps[4]["home"], steps[3]["home"])
        self.assertEqual(steps[0]["commands"] != [], platform == "darwin")
        if platform == "darwin":
            self.assertTrue(steps[0]["commands"][0].startswith("xattr -d com.apple.quarantine "))
            self.assertTrue(steps[0]["commands"][1].startswith("codesign -fs - "))

    def test_opencode_launcher_states_match_python(self):
        self.use("darwin")
        target = OPENCODE_TARGETS["darwin"]
        record = f"opencode-{OPENCODE_VERSION}-{target}"

        def recorded(text: str = "recorded"):
            self.write(".local/state/dl/opencode", f"{text}\n", 0o644)

        def foreign():
            self.write(".local/bin/opencode", b"#!/bin/sh\necho foreign\n")
            self.opencode()

        def foreign_recorded():
            foreign()
            recorded()

        def legacy_binary():
            self.write(".local/bin/opencode", b"MACH-binary")
            recorded()
            self.opencode()

        def legacy_elf_current():
            self.write(".local/bin/opencode", b"ELF!-binary")
            recorded(record)
            self.opencode()

        def managed_not_current():
            self.write(".local/bin/opencode", SHIM_TEXT + "\n")
            recorded()
            self.opencode()

        def managed_link():
            self.write(".opencode/bin/opencode", PROGRAM)
            self.link(".local/bin/opencode", self.home(".opencode/bin/opencode"))
            self.opencode()

        def foreign_link():
            self.write("elsewhere/opencode", PROGRAM)
            self.link(".local/bin/opencode", self.home("elsewhere/opencode"))
            self.opencode()

        def unrecorded_binary():
            self.write(".opencode/bin/opencode", PROGRAM)
            self.write(".local/bin/opencode", SHIM_TEXT)
            self.opencode()

        def unmanaged_binary():
            self.write(".opencode/bin/opencode", PROGRAM)
            self.write(".local/bin/opencode", SHIM_TEXT)
            recorded()
            self.home(".local/bin/opencode").chmod(0o644)
            self.opencode()

        def dangling_binary():
            self.link(".opencode/bin/opencode", self.home("nowhere"))
            self.opencode()

        def directory_launcher():
            self.home(".local/bin/opencode").mkdir(parents=True)
            self.opencode()

        scenarios = {
            "foreign": (foreign, 0, "installed", "· opencode is installed"),
            "foreign recorded": (foreign_recorded, 0, "installed", "· opencode is installed"),
            "legacy binary": (legacy_binary, 0, "installed", "↓ Downloading opencode ..."),
            "legacy elf current": (legacy_elf_current, 0, "installed", "↓ Downloading opencode ..."),
            "managed not current": (managed_not_current, 0, "installed", "↓ Downloading opencode ..."),
            "managed link": (managed_link, 1, "opencode/bin/opencode already exists", None),
            "foreign link": (foreign_link, 0, "installed", "· opencode is installed"),
            "unrecorded binary": (unrecorded_binary, 1, "opencode/bin/opencode already exists", None),
            "unmanaged binary": (unmanaged_binary, 1, "missing opencode", "· opencode is installed"),
            "dangling binary": (dangling_binary, 1, "opencode/bin/opencode already exists", None),
            "directory launcher": (directory_launcher, 1, "IsADirectoryError: [Errno 21] Is a directory: ", "↓ Downloading opencode ..."),
        }
        for name, (prepare, status, detail, first) in scenarios.items():
            self.case = name
            steps = self.compare(["opencode"], [(prepare, status)])
            self.assertIn(detail, self.details(steps[0])[0], name)
            self.assertEqual(steps[0]["stdout"][:1], [first] if first else [], name)

    def test_opencode_binary_launcher_without_a_record_crashes_like_python(self):
        self.use("darwin")
        cases = {
            "mach-o": b"\xcf\xfa\xed\xfe\x0c\x00\x00\x01",
            "start byte": b"#!/bin/sh\n\xff\xfe",
            "truncated": b"#!/bin/sh\n# \xe2\x82",
            "continuation": b"abc\xe2\x28\xa1",
            "surrogate": b"ab\xed\xa0\x80",
            "overlong": b"\xc0\xaf",
            "overlong three": b"ab\xe0\x80\x80",
            "three byte": b"\xe2\x82\x28",
            "four byte": b"\xf0\x9f\x98\x28",
            "four byte short": b"\xf0\x9f\x98",
            "too large": b"\xf4\x90\x80\x80",
            "valid": "#!/bin/sh\n# é €\n".encode(),
        }
        for name, content in cases.items():
            steps = self.compare(["opencode"], [(lambda content=content: self.write(".local/bin/opencode", content), 1 if name != "valid" else 0)])
            if name != "valid":
                self.assertTrue(self.details(steps[0])[0].startswith("UnicodeDecodeError: 'utf-8' codec can't decode"), (name, self.details(steps[0])))

    def test_opencode_retires_the_alias_like_python(self):
        self.use("linux")
        target = OPENCODE_TARGETS["linux"]
        record = f"opencode-{OPENCODE_VERSION}-{target}"

        def alias(text: str):
            def prepare():
                owned = self.home(".local/state/sync/dl-owned")
                owned.parent.mkdir(parents=True, exist_ok=True)
                owned.write_text(f"F\t{self.home('.local/bin/opencode2')}\nF\t{self.home('.local/state/dl/opencode2')}\n")
                self.write(".local/state/dl/opencode2", text, 0o644)
                self.write(".local/bin/opencode2", SHIM_TEXT + "\n")
                self.write(".opencode/bin/opencode2", SHIM_TEXT)
                self.opencode()
            return prepare

        def keeps_foreign():
            alias("opencode2-9.9.9-linux-x64\n")()
            self.write(".local/bin/opencode2", b"#!/bin/sh\necho mine\n")
            self.home(".opencode/bin/opencode2").unlink()
            self.write("elsewhere", SHIM_TEXT)
            self.link(".opencode/bin/opencode2", self.home("elsewhere"))

        def promoted_current():
            alias(f"opencode2-{OPENCODE_VERSION}-{target}\n")()
            self.write(".local/bin/opencode", SHIM_TEXT + "\n")
            self.write(".opencode/bin/opencode", PROGRAM)

        def unrelated_current():
            alias("something\n")()
            self.write(".local/bin/opencode", SHIM_TEXT + "\n")
            self.write(".opencode/bin/opencode", PROGRAM)
            self.write(".local/state/dl/opencode", f"{record}\n", 0o644)

        scenarios = {"upgrade": alias("opencode2-9.9.9-linux-x64\n"), "unrelated record": alias("something\n"), "foreign": keeps_foreign,
                     "promoted current": promoted_current, "unrelated current": unrelated_current}
        for name, prepare in scenarios.items():
            steps = self.compare(["opencode"], [(prepare, 0)])
            self.assertEqual(self.states(steps[0]), ["applied"], name)
            self.assertNotIn(".local/state/dl/opencode2", steps[0]["home"], name)
        promoted = self.compare(["opencode"], [(promoted_current, 0)])
        self.assertEqual(promoted[0]["stdout"], ["· opencode is current"])
        self.assertNotIn(".local/state/dl/opencode2", promoted[0]["home"])
        self.assertEqual(content(promoted[0]["home"][".local/state/dl/opencode"]), f"{record}\n")
        removal = self.compare(["opencode"], [(scenarios["upgrade"], 0)])
        self.assertNotIn(".local/bin/opencode2", removal[0]["home"])
        self.assertNotIn(".opencode/bin/opencode2", removal[0]["home"])

    def test_opencode_musl_detection_matches_python(self):
        self.use("linux")
        release = self.host_root / "etc/alpine-release"
        release.parent.mkdir(parents=True)
        cases = {
            "glibc": ("ldd (GNU libc) 2.39", False, ""),
            "musl": ("musl libc (x86_64)\nVersion 1.2.5", False, "-musl"),
            "loud musl": ("MUSL LIBC", False, "-musl"),
            "alpine release": ("ldd (GNU libc) 2.39", True, "-musl"),
            "no ldd": (None, False, ""),
        }
        for name, (text, alpine, suffix) in cases.items():
            self.case = name
            def prepare(text=text, alpine=alpine, suffix=suffix):
                if text is None:
                    (self.root / "bin/ldd").unlink()
                    self.minimal()
                else:
                    self.ldd(text)
                if alpine:
                    release.write_text("3.25.0\n")
                else:
                    release.unlink(missing_ok=True)
                self.opencode(suffix=suffix)

            steps = self.compare(["opencode"], [(prepare, 0)])
            self.assertEqual(content(steps[0]["home"][".local/state/dl/opencode"]), f"opencode-{OPENCODE_VERSION}-linux-x64{suffix}\n", name)

    def test_opencode_refusals_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.opencode_refusals_match_python_on(platform)

    def opencode_refusals_match_python_on(self, platform: str):
        self.use(platform)
        target = OPENCODE_TARGETS[platform]
        extension = "zip" if platform == "darwin" else "tar.gz"
        asset = f"opencode-{target}.{extension}"
        cases = {
            "metadata unavailable": (lambda: None, "could not resolve the latest GitHub release"),
            "unavailable": (lambda: self.opencode(serve=False), "download failed"),
            "refused": (lambda: self.refuse(self.opencode(), 500), "download failed"),
            "digest": (lambda: self.opencode(pinned=False), "checksum mismatch"),
            "missing member": (lambda: self.opencode(member="other"), f"{asset} is missing the opencode binary"),
            "prefixed member": (lambda: self.opencode(member="./opencode"), f"{asset} is missing the opencode binary"),
            "nested member": (lambda: self.opencode(member="bin/opencode"), f"{asset} is missing the opencode binary"),
            "empty member": (lambda: self.opencode(b""), f"{asset} is missing the opencode binary"),
            "directory member": (lambda: self.opencode(body=zip_pack({"opencode/": b""}) if platform == "darwin"
                                                      else pack({"opencode": None}, mode="w:gz")), f"{asset} is missing the opencode binary"),
            "not an archive": (lambda: self.opencode(body=b"not an archive"), f"{asset} is missing the opencode binary"),
        }
        for name, (prepare, reason) in cases.items():
            self.case = name
            steps = self.compare(["opencode"], [(prepare, 1)])
            self.expect_failure(steps[0], f"RuntimeError: install opencode skipped: {reason}")
            self.assertEqual(steps[0]["stderr"], [f"✗ Skipping opencode: {reason}"], (platform, name))
            self.assertNotIn(".local/state/dl/opencode", steps[0]["home"], (platform, name))
            self.assertNotIn(".local/bin/opencode", steps[0]["home"], (platform, name))
            self.assertEqual([key for key in steps[0]["home"] if ".opencode.<stage>" in key], [], (platform, name))

    def test_opencode_signing_failures_match_python(self):
        self.use("darwin")

        def failing():
            self.opencode()
            self.signing.write_text("7")

        steps = self.compare(["opencode"], [(failing, 1)])
        self.expect_failure(steps[0], "InstallError: command failed (7): codesign -fs - ")
        self.assertIn(".opencode/bin/.opencode.<stage>", steps[0]["home"])
        self.assertNotIn(".local/bin/opencode", steps[0]["home"])
        self.minimal(programs=tuple(name for name in MINIMAL if name != "cksum"))
        (self.root / "minimal-bin/xattr").unlink()
        missing = self.compare(["opencode"], [(self.opencode, 1)])
        self.expect_failure(missing[0], "FileNotFoundError: [Errno 2] No such file or directory: 'xattr'")

    def test_commands_run_with_the_managed_nodejs_first_on_path(self):
        self.use("darwin")

        def managed():
            bin_dir = self.home(".local/share/nodejs/current/bin")
            bin_dir.mkdir(parents=True)
            for name, text in (("node", "#!/bin/sh\n"), ("codesign", f"#!/bin/sh\nprintf 'managed codesign\\n' >> '{self.commands}'\n"),
                               ("file", "#!/bin/sh\necho 'Mach-O managed'\n")):
                (bin_dir / name).write_text(text)
                (bin_dir / name).chmod(0o755)
            self.write(".local/bin/opencode", b"#!/bin/sh\n")
            self.write(".local/state/dl/opencode", "legacy\n", 0o644)
            self.opencode()

        steps = self.compare(["opencode"], [(managed, 0)])
        self.assertEqual([line for line in steps[0]["commands"] if "codesign" in line], ["managed codesign"])
        self.assertEqual(steps[0]["stdout"][0], "↓ Downloading opencode ...")

    @unittest.skipIf(xsh_prepared.updating(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        self.use("linux")
        name = "XshHarnessATests.test_a_symlinked_directory_launcher_is_replaced_like_python.json"
        recorded = json.loads((xsh_prepared.FIXTURES / self.fixture.module / name).read_text())[0]
        directory = self.root / "corrupted"
        directory.mkdir()

        recorded["home"]["extra"] = "unexpected entry"
        (directory / self.fixture.path.name).write_text(json.dumps([recorded]))
        self.fixture = xsh_prepared.Fixture(self, self.root, directory)
        with self.assertRaisesRegex(self.failureException, "observation 1 of"):
            self.compare(["codex"], [(self.linked_directory, 0)])


def shutil_rmtree(path: Path):
    import shutil

    shutil.rmtree(path, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
