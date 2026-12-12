"""`sync tools` for single-binary release tools through the XSH executor over served GitHub feeds, sums and assets, replayed against fixtures recorded from the Python executor."""

from __future__ import annotations

import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import unittest
import zipfile
from pathlib import Path
from typing import Any

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import test_integration  # noqa: E402
import xsh_prepared  # noqa: E402
from test_xsh_uninstall import corruptions  # noqa: E402

SHIM = '''"""Serve Python sync's urllib requests from `SYNC_XSH_OFFLINE_URLS` with ETags, ranged-only statuses and an emulated host."""

import io
import json
import os
import platform
import urllib.error
import urllib.request
from email.message import Message

_MAP = os.environ.get("SYNC_XSH_OFFLINE_URLS", "")
_HOST = os.environ.get("SYNC_TEST_UNAME", "").split()


class _Response(io.BytesIO):
    def __init__(self, body, url, etag):
        super().__init__(body)
        self.url = url
        self.status = 200
        self.headers = Message()
        if etag:
            self.headers["ETag"] = etag

    def geturl(self):
        return self.url


def _urlopen(request, data=None, timeout=None, **_):
    target = request.full_url if isinstance(request, urllib.request.Request) else str(request)
    ranged = isinstance(request, urllib.request.Request) and request.get_header("Range") is not None
    with open(_MAP) as stream:
        fixtures = json.load(stream)
    for _ in range(10):
        entry = fixtures.get(target)
        if entry is None:
            raise urllib.error.URLError(f"offline fixture has no {target}")
        if "location" in entry:
            target = entry["location"]
            continue
        status = entry.get("status", 200)
        if not ranged and "status_unranged" in entry:
            status = entry["status_unranged"]
        if not 200 <= status < 300:
            raise urllib.error.HTTPError(target, status, "fixture status", Message(), None)
        body = b""
        if "path" in entry:
            with open(entry["path"], "rb") as stream:
                body = stream.read()
        return _Response(body, target, entry.get("etag", ""))
    raise urllib.error.URLError(f"too many redirects from {target}")


if _MAP:
    urllib.request.urlopen = _urlopen
if _HOST:
    platform.system = lambda: _HOST[0]
    platform.machine = lambda: _HOST[1]
'''

PLATFORMS = {"darwin": ("Darwin", "arm64", "aarch64"), "linux": ("Linux", "x86_64", "x86_64")}
OWNERS = {"e": ("laputa-systems", "e"), "fz": ("laputa-systems", "fz"), "fastermod": ("laputa-systems", "fastermod"),
          "tm": ("laputa-systems", "tm"), "srv": ("laputa-systems", "srv"), "diff-pretty": ("laputa-systems", "diff-pretty"),
          "vault": ("laputa-systems", "vault"), "rage": ("laputa-systems", "rage"), "stuff": ("laputa-systems", "stuff"),
          "ish": ("joshuarli", "ish"), "gh": ("joshuarli", "gh"), "syncthing": ("joshuarli", "syncthing"),
          "slsk": ("joshuarli", "slsk"), "bylaws": ("joshuarli", "swift-bylaws"), "shuck": ("joshuarli", "shck"),
          "mactop": ("joshuarli", "mactop"), "view": ("joshuarli", "view")}
STATIC = ("ish", "rage", "slsk", "shuck")
MUSL = ("e", "fz", "fastermod", "tm", "srv", "diff-pretty", "vault", "syncthing", "stuff", "gh")
PREFIXED = ("vault", "syncthing", "shuck")
INSTALL_NAMES = {"shuck": "shellcheck", "lz": "less"}
SHA = "a" * 40
SEEDED = tuple(f".local/share/buildlib/cache/{tool}" for tool in test_integration.XshToolsFixture.BUNDLES)


def tar_xz(members: dict[str, bytes]) -> bytes:
    """A tar.xz of regular files, plus every `fifo:` name as a FIFO and every `link:NAME=TARGET` key as a symlink."""
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:xz") as bundle:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size, info.mode = len(data), 0o644
            if name.startswith("fifo:"):
                info.name, info.type, info.size = name[5:], tarfile.FIFOTYPE, 0
            elif name.startswith("link:"):
                info.name, info.linkname = name[5:].split("=", 1)
                info.type, info.size = tarfile.SYMTYPE, 0
            bundle.addfile(info, io.BytesIO(data) if info.size else None)
    return buffer.getvalue()


def tar_gz(members: dict[str, bytes]) -> bytes:
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as bundle:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size, info.mode = len(data), 0o644
            bundle.addfile(info, io.BytesIO(data))
    return buffer.getvalue()


def zipped(members: dict[str, bytes]) -> bytes:
    """A zip of regular files, plus every `link:NAME=TARGET` key as a symlink entry."""
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as bundle:
        for name, data in members.items():
            if name.startswith("link:"):
                link, target = name[5:].split("=", 1)
                info = zipfile.ZipInfo(link)
                info.create_system, info.external_attr = 3, 0o120777 << 16
                bundle.writestr(info, target)
            else:
                bundle.writestr(name, data)
    return buffer.getvalue()


def program(tool: str, version: str) -> bytes:
    return f"#!/bin/sh\nprintf '%s\\n' '{tool} {version}'\n".encode()


class XshReleaseToolsTests(test_integration.XshToolsIntegrationTests):
    """`sync tools` for single-binary release tools over a served fixture, checked against the recorded fixtures in `tools/sync/fixtures/test_xsh_tools_release`."""

    maxDiff = None

    def setUp(self):
        super().setUp()
        self.fixture = xsh_prepared.Fixture(self, self.root)
        self.fixtures: dict[str, dict[str, Any]] = {}
        self.files = self.root / "served"
        self.files.mkdir()
        shim = self.root / "shim"
        shim.mkdir()
        (shim / "sitecustomize.py").write_text(SHIM)
        self.commands = self.root / "commands.log"
        self.signing = self.root / "signing-status"
        self._script("bin/xattr", f"#!/bin/sh\nprintf 'xattr %s\\n' \"$*\" >> '{self.commands}'\n"
                                  "printf 'xattr: No such xattr: com.apple.quarantine\\n' >&2\nexit 1\n")
        self._script("bin/codesign", f"#!/bin/sh\nprintf 'codesign %s\\n' \"$*\" >> '{self.commands}'\n"
                                     f"cksum \"$3\" >> '{self.commands}'\n"
                                     f"[ ! -f '{self.signing}' ] || exit \"$(cat '{self.signing}')\"\n")
        self.setenv("SYNC_VERBOSE", "1")
        self.setenv("SYNC_JOBS", "1")
        self.env["PYTHONPATH"] = os.pathsep.join([str(shim), self.env["PYTHONPATH"]])
        self.use("darwin")

    def setenv(self, name: str, value: str):
        self.env[name] = self.xsh_env[name] = value

    def use(self, platform: str):
        """Make the executor see this host: `uname` for the launcher and `platform` for Python's installer."""
        self.platform = platform
        system, machine, self.arch = PLATFORMS[platform]
        self._script("bin/uname", f"#!/bin/sh\ncase \"$1\" in -s) echo {system} ;; -m) echo {machine} ;; *) exec /usr/bin/uname \"$@\" ;; esac\n")
        self.setenv("SYNC_TEST_UNAME", f"{system} {machine}")
        self.triple = f"{self.arch}-apple-darwin" if platform == "darwin" else f"{self.arch}-unknown-linux-musl"

    def publish(self):
        fixtures = self.root / "urls.json"
        fixtures.write_text(json.dumps(self.fixtures))
        self.setenv("SYNC_XSH_OFFLINE_URLS", str(fixtures))

    def put(self, url: str, body: bytes, **extra: object):
        path = self.files / hashlib.sha256(url.encode()).hexdigest()
        path.write_bytes(body)
        self.fixtures[url] = {"path": str(path), **extra}
        self.publish()

    def refuse(self, url: str, status: int, **extra: object):
        self.fixtures[url] = {"status": status, **extra}
        self.publish()

    def unserve(self, url: str):
        self.fixtures.pop(url)
        self.publish()

    def feed(self, repository: str, tags: list[tuple[str, str]]):
        entries = "".join(f'<entry><updated>{updated}</updated><link rel="alternate" href="https://github.com/{repository}/releases/tag/{tag}"/></entry>'
                          for tag, updated in tags)
        self.put(f"https://github.com/{repository}/releases.atom", f'<?xml version="1.0"?><feed>{entries}</feed>'.encode())

    def sums(self, base: str, lines: dict[str, str]):
        self.put(f"{base}/SHA256SUMS", "".join(f"{digest}  {name}\n" for name, digest in lines.items()).encode())

    def target(self, tool: str) -> str:
        if self.platform == "darwin":
            return f"{self.arch}-apple-darwin"
        if tool in STATIC:
            return f"{self.arch}-unknown-linux-musl-static"
        return f"{self.arch}-unknown-linux-musl" if tool in MUSL else f"{self.arch}-unknown-linux-gnu"

    def release(self, tool: str, tag: str = "v1", etag: str = '"one"', *, extension: str = "tar.xz", candidate: str = "",
                members: dict[str, bytes] | None = None, tags: list[tuple[str, str]] | None = None, feed: bool = True,
                body: bytes | None = None, **extra: object) -> str:
        """Serve a tool's feed and archive; returns the archive URL."""
        owner, repository = OWNERS[tool]
        if feed:
            self.feed(f"{owner}/{repository}", tags or [(tag, "2026-01-02T00:00:00Z")])
        stem = candidate or f"{tool}-{self.target(tool)}"
        inner = "bylaws" if tool == "bylaws" else stem
        content = {inner: program(tool, tag)} if members is None else members
        packed = body if body is not None else (tar_xz(content) if extension == "tar.xz" else zipped(content))
        url = f"https://github.com/{owner}/{repository}/releases/download/{tag}/{stem}.{extension}"
        self.put(url, packed, etag=etag, **extra)
        return url

    def prerelease(self, tool: str, repository: str, *, tag: str = f"release-{SHA}", etag: str = '"one"', extension: str = "tar.xz",
                   members: dict[str, bytes] | None = None, listed: bool = True, digest: str = "", sums: bool = True,
                   feed: bool = True, **extra: object) -> str:
        """Serve a sha prerelease feed, archive and SHA256SUMS; returns the archive name."""
        if feed:
            self.feed(repository, [(tag, "2026-01-02T00:00:00Z")])
        stem = f"{tool}-{self.arch}-apple-darwin" if self.platform == "darwin" else f"{tool}-{self.arch}-unknown-linux-musl-static"
        content = {stem: program(tool, tag)} if members is None else members
        packed = tar_xz(content) if extension == "tar.xz" else zipped(content)
        name = f"{stem}.{extension}"
        base = f"https://github.com/{repository}/releases/download/{tag}"
        self.put(f"{base}/{name}", packed, etag=etag, **extra)
        if sums:
            self.sums(base, {name: digest or hashlib.sha256(packed).hexdigest()} if listed else {"other.tar.xz": "0" * 64})
        return name

    def normalize(self, text: str) -> str:
        text = re.sub(r"(\.local/bin/)\.([\w-]+)\.\w{6,}(?:\.tmp)?", r"\1.\2.<stage>", text)
        return re.sub(r"(Applications/\.(?:mactop|view)(?:-previous)?)\.\w{6,}", r"\1.<stage>", text)

    def snapshot(self) -> dict[str, tuple[Any, ...]]:
        home = self.root / "home"
        found: dict[str, tuple[Any, ...]] = {}
        for path in sorted(home.rglob("*")):
            relative = self.normalize(str(path.relative_to(home)))
            if path.is_symlink():
                found[relative] = ("link", os.readlink(path))
            elif path.is_dir():
                found[relative] = ("dir", path.stat().st_mode & 0o777) if relative.startswith(("Applications", "Library")) else ("dir",)
            elif path.name == "dl-owned.lock":
                found[relative] = ("lock",)
            elif path.name == "dl-owned" or path.name.endswith(".verified.json"):
                found[relative] = ("record", path.stat().st_mode & 0o777, path.read_text().splitlines() if path.name == "dl-owned" else json.loads(path.read_text()))
            else:
                found[relative] = ("file", path.stat().st_mode & 0o777, hashlib.sha256(path.read_bytes()).hexdigest())
        return found

    def replays(self) -> bool:
        return (type(self) is XshReleaseToolsTests or xsh_prepared.recording()
                or (xsh_prepared.FIXTURES / self.fixture.module).is_dir())

    def tree(self) -> dict[str, str]:
        return {self.normalize(name): entry for name, entry in xsh_prepared.tree(self.root / "home", self.root, SEEDED).items()}

    def observe(self, result) -> dict[str, Any]:
        commands = self.commands.read_text().splitlines() if self.commands.exists() else []
        self.commands.unlink(missing_ok=True)
        lines = result.stdout.splitlines()
        observed = {"stdout": [self.normalize(line) for line in lines[:-1]], "stderr": [self.normalize(line) for line in result.stderr.splitlines() if not line.startswith("sh: ")],
                    "report": json.loads(self.normalize(lines[-1])), "home": self.snapshot(), "commands": [self.normalize(line) for line in commands]}
        if self.replays():
            observed["tree"] = self.tree()
        return observed

    def recorded(self, step: dict[str, Any]) -> dict[str, Any]:
        """The step as a fixture holds it: the home as its tree, and the host name and the invoking user's id masked."""
        kept = {key: value for key, value in step.items() if key != "home"}
        self.assertEqual(kept["report"]["host"], os.uname().nodename.split(".")[0])
        kept["report"] = {**kept["report"], "host": "$HOST"}
        return json.loads(json.dumps(kept).replace(f"gui/{os.getuid()}", "gui/$UID"))

    def trace(self, executor: str, tools: list[str], steps) -> list[dict[str, Any]]:
        self.reset_home()
        self.fixtures.clear()
        self.publish()
        self.commands.unlink(missing_ok=True)
        self.signing.unlink(missing_ok=True)
        observed = []
        for prepare, status in steps:
            prepare()
            observed.append(self.observe(self.sync_with(executor, "tools", *tools, "--json", status=status)))
        return observed

    def compare(self, tools: list[str], steps) -> list[dict[str, Any]]:
        """Run the steps on a fresh home and check each observation against the recorded one; returns what the run observed."""
        if not self.replays():
            outcomes = [self.trace(executor, tools, steps) for executor in ("python", "xsh")]
            for index, (python, xsh) in enumerate(zip(outcomes[0], outcomes[1])):
                self.assertEqual(xsh, python, f"step {index}")
            return outcomes[0]
        outcome = self.trace(self.fixture.executor, tools, steps)
        for step in outcome:
            self.fixture.check(self.recorded(step))
        return outcome

    def states(self, step: dict[str, Any]) -> list[str]:
        return [task["state"] for task in step["report"]["tasks"]]

    def details(self, step: dict[str, Any]) -> list[str]:
        return [task["detail"] for task in step["report"]["tasks"]]

    def test_generic_release_tools_install_repeat_and_replace_like_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.generic_release_tools_install_repeat_and_replace_like_python_on(platform)

    def generic_release_tools_install_repeat_and_replace_like_python_on(self, platform: str):
        self.use(platform)
        tools = ["fastermod", "tm", "fz", "ish", "bylaws", "shuck", "vault", "e", "rage", "gh"]
        if platform == "linux":
            tools.remove("bylaws")
        keygen = self.root / "home/.local/bin/rage-keygen"
        elsewhere = self.root / "elsewhere"
        elsewhere.write_text("kept")

        def fresh():
            extras = {"docs/readme": b"readme", "link:evil=../../escape": b""}
            self.release("fastermod", members={f"fastermod-{self.target('fastermod')}": program("fastermod", "v1"), "fifo:pipe": b"", **extras})
            self.release("tm", extension="zip", members={f"tm-{self.target('tm')}": program("tm", "v1"), **extras})
            self.release("fz", candidate=f"fz-{self.target('fz')}-static" if platform == "linux" else "")
            self.release("ish")
            if platform == "darwin":
                self.release("bylaws")
            self.release("shuck", tag="release-7", tags=[("v9", "2026-03-01T00:00:00Z"), ("release-7", "2026-01-02T00:00:00Z"),
                                                         ("release-6", "2026-01-01T00:00:00Z")])
            self.release("vault", tag="release-3", tags=[("v9", "2026-03-01T00:00:00Z"), ("release-3", "2026-01-02T00:00:00Z")])
            self.release("e")
            self.release("rage")
            self.release("gh")
            keygen.parent.mkdir(parents=True, exist_ok=True)
            keygen.write_text("stale")
            (keygen.parent / "ish").write_text("legacy launcher without a record")
            (keygen.parent / "e").symlink_to(elsewhere)

        def repeat():
            pass

        def repaired():
            (keygen.parent / "fz").unlink()

        def newer():
            for tool in ("fastermod", "ish", "rage"):
                self.release(tool, tag="v2", etag='"two"', tags=[("v2", "2026-02-01T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")])

        steps = self.compare(tools, [(fresh, 0), (repeat, 0), (newer, 0), (repaired, 0)])
        self.assertEqual([line for line in steps[3]["stdout"] if line.startswith("✓ Installed ")], [f"✓ Installed {self.root}/home/.local/bin/fz"], platform)
        self.assertEqual(steps[3]["home"][".local/bin/fz"], steps[0]["home"][".local/bin/fz"])
        self.assertEqual(self.states(steps[0]), ["applied"] * len(tools), platform)
        self.assertEqual(len([line for line in steps[0]["stdout"] if line.startswith("✓ Installed ")]), len(tools), platform)
        self.assertEqual(len([line for line in steps[1]["stdout"] if " is current (" in line]), len(tools), platform)
        self.assertEqual([line for line in steps[1]["stdout"] if line.startswith(("✓", "↓"))], [], platform)
        self.assertEqual(sorted(line.split(" ")[-1] for line in steps[2]["stdout"] if line.startswith("✓ Installed ")),
                         sorted(str(self.root / "home/.local/bin" / tool) for tool in ("fastermod", "ish", "rage")), platform)
        home = steps[0]["home"]
        self.assertEqual(home[".local/bin/fastermod"], ("file", 0o711, hashlib.sha256(program("fastermod", "v1")).hexdigest()))
        self.assertEqual(home[".local/bin/shellcheck"][0], "file")
        self.assertEqual(home[".local/bin/rage-keygen"], ("link", "rage"))
        self.assertEqual(home[".local/bin/ish"], ("file", 0o711, hashlib.sha256(program("ish", "v1")).hexdigest()))
        self.assertEqual(home[".local/bin/e"][0], "file")
        self.assertEqual(elsewhere.read_text(), "kept")
        self.assertEqual(steps[1]["home"], home)
        self.assertEqual(steps[2]["home"][".local/bin/fastermod"][2], hashlib.sha256(program("fastermod", "v2")).hexdigest())
        self.assertEqual(steps[2]["home"][".local/state/dl/fastermod"], ("file", 0o644, hashlib.sha256(b'"two"\n').hexdigest()))
        self.assertEqual(steps[0]["commands"] == [], platform == "linux")
        self.assertTrue(any(line == "↓ Downloading tm-" + self.target("tm") + ".zip ..." for line in steps[0]["stdout"]), platform)

    def expect_failure(self, step: dict[str, Any], *fragments: str):
        self.assertEqual(self.states(step), ["failed"])
        for fragment in fragments:
            self.assertIn(fragment, self.details(step)[0])

    def test_archive_refusals_and_kept_installs_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.archive_refusals_and_kept_installs_match_python_on(platform)

    def archive_refusals_and_kept_installs_match_python_on(self, platform: str):
        self.use(platform)
        stem = f"fastermod-{self.target('fastermod')}"
        broken_archive = {
            "no release": (lambda: self.unserve("https://github.com/laputa-systems/fastermod/releases.atom"),
                           "install fastermod skipped: no release found", True),
            "unavailable": (lambda: self.refuse(f"https://github.com/laputa-systems/fastermod/releases/download/v1/{stem}.tar.xz", 404),
                            f"{stem} archive is not available in v1", True),
            "download": (lambda: self.release("fastermod", etag='"two"', status_unranged=500), f"{stem}.tar.xz is not available in v1", False),
            "member": (lambda: self.release("fastermod", etag='"two"', members={"other": b"x"}), f"{stem}.tar.xz does not contain {stem}", False),
            "not an archive": (lambda: self.release("fastermod", etag='"two"', body=b"not an archive"), "does not contain", False),
        }
        for name, (damage, fragment, kept) in broken_archive.items():
            def fresh():
                self.release("fastermod")

            def broken(damage=damage):
                fresh()
                damage()

            refused = self.compare(["fastermod"], [(broken, 1)])
            self.expect_failure(refused[0], fragment)
            self.assertEqual(self.snapshot().get(".local/bin/fastermod"), None, (platform, name))
            result = self.compare(["fastermod"], [(fresh, 0), (broken, 0 if kept else 1)])
            self.assertEqual(self.states(result[1]), ["applied"] if kept else ["failed"], (platform, name))
            if kept:
                self.assertIn("! Warning: keeping installed fastermod (", "\n".join(result[1]["stderr"]))
                self.assertEqual(result[1]["home"][".local/bin/fastermod"], result[0]["home"][".local/bin/fastermod"])

    def directory_at_the_launcher(self):
        (self.root / "home/.local/bin/fastermod").mkdir(parents=True)

    def test_a_directory_at_the_launcher_is_not_an_install(self):
        result = self.compare(["fastermod"], [(self.directory_at_the_launcher, 1)])
        self.expect_failure(result[0], "install fastermod skipped: no release found")

    @unittest.skipIf(xsh_prepared.recording(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        source = xsh_prepared.FIXTURES / self.fixture.module / "XshReleaseToolsTests.test_a_directory_at_the_launcher_is_not_an_install.json"
        recorded = json.loads(source.read_text())
        observation = self.recorded(self.trace(self.fixture.executor, ["fastermod"], [(self.directory_at_the_launcher, 1)])[0])
        directory = self.root / "corrupted"
        directory.mkdir()
        replay = directory / self.fixture.path.name

        def replays(fixture: list[object]) -> None:
            replay.write_text(json.dumps(fixture))
            xsh_prepared.Fixture(self, self.root, directory).check(observation)

        replays(recorded)
        corrupted = list(corruptions(recorded[0]))
        self.assertGreater(len(corrupted), 20)
        for where, value in corrupted:
            with self.subTest(corrupted=where), self.assertRaises(self.failureException):
                replays([value])

    def test_a_missing_quarantine_tool_fails_like_python(self):
        self.use("darwin")
        tools = self.root / "minimal-bin"
        tools.mkdir()
        for name in ("sh", "dirname", "cat", "mkdir", "mv", "rm", "ls", "env", "cksum", "printf", "uname", "date", "sleep", "tr", "head", "sed"):
            for directory in ("/bin", "/usr/bin"):
                if (Path(directory) / name).exists() and not (tools / name).exists():
                    (tools / name).symlink_to(Path(directory) / name)
        (tools / "uname").unlink()
        (tools / "uname").symlink_to(self.root / "bin/uname")
        (tools / "codesign").symlink_to(self.root / "bin/codesign")
        self.setenv("PATH", str(tools))

        def served():
            self.release("fastermod")

        result = self.compare(["fastermod"], [(served, 1)])
        self.expect_failure(result[0], "FileNotFoundError: [Errno 2] No such file or directory: 'xattr'")
        self.assertIn(".local/bin/.fastermod.<stage>", result[0]["home"])

    def test_failed_signing_leaves_the_staged_file_like_python(self):
        self.use("darwin")

        def fresh():
            self.release("fastermod")
            self.signing.write_text("7")

        result = self.compare(["fastermod"], [(fresh, 1)])
        self.expect_failure(result[0], "InstallError: command failed (7): codesign -fs - ")
        self.assertIn(".local/bin/.fastermod.<stage>", result[0]["home"])
        self.assertNotIn(".local/bin/fastermod", result[0]["home"])
        self.assertNotIn(".local/state/dl/fastermod", result[0]["home"])

    def test_commands_run_with_the_managed_nodejs_first_on_path(self):
        self.use("darwin")

        def managed():
            bin_dir = self.root / "home/.local/share/nodejs/current/bin"
            bin_dir.mkdir(parents=True)
            for name, text in (("node", "#!/bin/sh\n"), ("codesign", f"#!/bin/sh\nprintf 'managed codesign\\n' >> '{self.commands}'\n")):
                (bin_dir / name).write_text(text)
                (bin_dir / name).chmod(0o755)
            self.release("fastermod")

        steps = self.compare(["fastermod"], [(managed, 0)])
        self.assertEqual([line for line in steps[0]["commands"] if "codesign" in line], ["managed codesign"])

    def raw(self, tag: str = "v1", etag: str = '"one"', body: bytes | None = None, *, sums: str = "ok", **extra: object) -> str:
        base = f"https://github.com/laputa-systems/stuff/releases/download/{tag}"
        asset = f"stuff-{self.target('stuff')}"
        self.feed("laputa-systems/stuff", [(tag, "2026-01-02T00:00:00Z")])
        content = program("stuff", tag) if body is None else body
        self.put(f"{base}/{asset}", content, etag=etag, **extra)
        if sums == "ok":
            self.sums(base, {asset: hashlib.sha256(content).hexdigest()})
        elif sums == "unlisted":
            self.sums(base, {"other": "0" * 64})
        elif sums == "wrong":
            self.sums(base, {asset: "1" * 64})
        return base

    def test_raw_stuff_release_matches_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.raw_stuff_release_matches_python_on(platform)

    def raw_stuff_release_matches_python_on(self, platform: str):
        self.use(platform)
        asset = f"stuff-{self.target('stuff')}"
        steps = self.compare(["stuff"], [(self.raw, 0), (self.raw, 0), (lambda: self.raw("v2", '"two"'), 0)])
        self.assertEqual(self.states(steps[0]), ["applied"], platform)
        self.assertEqual(steps[0]["stdout"][0], f"↓ Downloading {asset} ...")
        self.assertIn(" is current (v1)", "\n".join(steps[1]["stdout"]))
        self.assertEqual(steps[2]["home"][".local/bin/stuff"], ("file", 0o711, hashlib.sha256(program("stuff", "v2")).hexdigest()))
        self.assertEqual(steps[2]["home"][".local/state/dl/stuff"][0], "file")
        refusals = {
            "sums missing": (lambda: self.raw(sums="none"), "SHA256SUMS download failed"),
            "sums unlisted": (lambda: self.raw(sums="unlisted"), f"{asset} is not listed in SHA256SUMS"),
            "digest": (lambda: self.raw(sums="wrong"), f"{asset} checksum mismatch"),
            "download": (lambda: self.raw(status_unranged=500), f"{asset} is not available in v1"),
        }
        for name, (prepare, fragment) in refusals.items():
            refused = self.compare(["stuff"], [(prepare, 1)])
            self.expect_failure(refused[0], fragment)
            self.assertNotIn(".local/bin/stuff", refused[0]["home"], (platform, name))
        asset_url = f"https://github.com/laputa-systems/stuff/releases/download/v1/{asset}"
        for name, damage in {"missing": lambda: self.unserve(asset_url), "no feed": lambda: self.unserve("https://github.com/laputa-systems/stuff/releases.atom")}.items():
            def damaged(damage=damage):
                self.raw()
                damage()

            refused = self.compare(["stuff"], [(damaged, 1)])
            self.expect_failure(refused[0], "is not available in v1" if name == "missing" else "no release found")
            kept = self.compare(["stuff"], [(self.raw, 0), (damaged, 0)])
            self.assertIn("! Warning: keeping installed stuff (", "\n".join(kept[1]["stderr"]), (platform, name))

    def test_sha_prerelease_tools_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.sha_prerelease_tools_match_python_on(platform)

    def sha_prerelease_tools_match_python_on(self, platform: str):
        self.use(platform)
        repositories = {"img": "joshuarli/img", "lz": "joshuarli/lz", "cargo-mutants": "laputa-systems/cargo-mutants"}
        other = "b" * 40

        def fresh():
            self.prerelease("img", repositories["img"])
            self.prerelease("lz", repositories["lz"], extension="zip")
            self.prerelease("cargo-mutants", repositories["cargo-mutants"])

        def newer():
            self.prerelease("img", repositories["img"], tag=f"release-{other}", etag='"two"')
            self.prerelease("cargo-mutants", repositories["cargo-mutants"], etag='"three"')

        steps = self.compare(["img", "lz", "cargo-mutants"], [(fresh, 0), (fresh, 0), (newer, 0)])
        self.assertEqual(self.states(steps[0]), ["applied"] * 3, platform)
        self.assertEqual(steps[0]["home"][".local/state/dl/less"][0], "file")
        self.assertEqual(steps[0]["home"][".local/bin/less"][1], 0o711)
        self.assertEqual(len([line for line in steps[1]["stdout"] if " is current (release-" in line]), 3, platform)
        self.assertIn(f"✓ Installed {self.root}/home/.local/bin/img", steps[2]["stdout"])
        self.assertNotIn(f"✓ Installed {self.root}/home/.local/bin/less", steps[2]["stdout"])
        self.assertEqual(steps[2]["home"][".local/state/dl/img"], ("file", 0o644, hashlib.sha256(f'release-{other}:"two"\n'.encode()).hexdigest()))
        stem = f"img-{self.arch}-apple-darwin" if platform == "darwin" else f"img-{self.arch}-unknown-linux-musl-static"
        base = f"https://github.com/joshuarli/img/releases/download/release-{SHA}"
        refusals = {
            "digest": (lambda: self.prerelease("img", repositories["img"], digest="1" * 64), "release checksum mismatch"),
            "unlisted": (lambda: self.prerelease("img", repositories["img"], listed=False), f"{stem}.tar.xz is not listed in SHA256SUMS"),
            "sums": (lambda: self.prerelease("img", repositories["img"], sums=False), "SHA256SUMS download failed"),
            "download": (lambda: self.prerelease("img", repositories["img"], status_unranged=500), f"{stem}.tar.xz download failed"),
            "member": (lambda: self.prerelease("img", repositories["img"], members={"other": b"x"}), f"{stem}.tar.xz does not contain {stem}"),
            "tag": (lambda: self.prerelease("img", repositories["img"], tag="release-latest"), "no valid release-<sha> prerelease found"),
            "no feed": (lambda: (self.prerelease("img", repositories["img"]), self.unserve(f"https://github.com/{repositories['img']}/releases.atom")),
                        "no valid release-<sha> prerelease found"),
            "archive": (lambda: (self.prerelease("img", repositories["img"]), self.unserve(f"{base}/{stem}.tar.xz")),
                        f"{base}/{stem} archive is unreachable"),
        }
        for name, (prepare, fragment) in refusals.items():
            refused = self.compare(["img"], [(prepare, 1)])
            self.expect_failure(refused[0], fragment)
            self.assertNotIn(".local/bin/img", refused[0]["home"], (platform, name))
        for name in ("tag", "no feed", "archive"):
            kept = self.compare(["img"], [(lambda: self.prerelease("img", repositories["img"]), 0), (refusals[name][0], 0)])
            self.assertIn("! Warning: keeping installed img (", "\n".join(kept[1]["stderr"]), (platform, name))

    def test_zzz_matches_python(self):
        self.use("darwin")
        refused = self.compare(["zzz"], [(lambda: None, 1)])
        self.expect_failure(refused[0], "only Linux x86_64 and aarch64 musl static releases are published")
        self.use("linux")
        repository = "laputa-systems/zzz"
        stem = "zzz-linux-musl-static-x86_64"

        def served(tag: str = "release-1", etag: str = '"one"', *, extension: str = "tar.xz", members: dict[str, bytes] | None = None,
                   digest: str = "", sums: bool = True, feed: bool = True, **extra: object):
            if feed:
                self.feed(repository, [(tag, "2026-01-02T00:00:00Z")])
            packed = (tar_xz if extension == "tar.xz" else zipped)({stem: program("zzz", tag)} if members is None else members)
            base = f"https://github.com/{repository}/releases/download/{tag}"
            self.put(f"{base}/{stem}.{extension}", packed, etag=etag, **extra)
            if sums:
                self.sums(base, {f"{stem}.{extension}": digest or hashlib.sha256(packed).hexdigest()})

        steps = self.compare(["zzz"], [(served, 0), (served, 0), (lambda: served("release-2", '"two"', extension="zip"), 0)])
        self.assertEqual(steps[0]["home"][".local/bin/zzz"], ("file", 0o711, hashlib.sha256(program("zzz", "release-1")).hexdigest()))
        self.assertIn("· zzz is current (release-1)", steps[1]["stdout"])
        self.assertEqual(steps[2]["home"][".local/state/dl/zzz"][0], "file")
        refusals = {
            "no release": (lambda: served(feed=False), "no release found"),
            "digest": (lambda: served(digest="1" * 64), "release checksum mismatch"),
            "sums": (lambda: served(sums=False), f"{stem}.tar.xz is not listed in SHA256SUMS"),
            "download": (lambda: served(status_unranged=500), f"{stem}.tar.xz download failed"),
            "member": (lambda: served(members={"other": b"x"}), f"{stem}.tar.xz does not contain {stem}"),
        }
        for prepare, fragment in refusals.values():
            refused = self.compare(["zzz"], [(prepare, 1)])
            self.expect_failure(refused[0], fragment)
        unavailable = self.compare(["zzz"], [(served, 0), (lambda: self.refuse(f"https://github.com/{repository}/releases/download/release-1/{stem}.tar.xz", 404), 0)])
        self.assertIn("! Warning: keeping installed zzz (", "\n".join(unavailable[1]["stderr"]))

    def test_cargo_llvm_cov_matches_python(self):
        mirrored = re.findall(r'"([\w-]+)", "([0-9a-f]{64})"', (SOURCE / "sync_release_tools.xsh").read_text())
        self.assertEqual(sorted(triple for triple, _ in mirrored), ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"])
        pinned = re.findall(r'"([\w-]+)", "([0-9a-f]{64})"', (SOURCE / "installer.py").read_text()) if xsh_prepared.recording() else mirrored
        self.fixture.check([pair for pair in pinned if pair in mirrored])
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.cargo_llvm_cov_matches_python_on(platform)

    def cargo_llvm_cov_matches_python_on(self, platform: str):
        self.use(platform)
        asset = f"cargo-llvm-cov-{self.triple}.tar.gz"
        url = f"https://github.com/taiki-e/cargo-llvm-cov/releases/download/v0.9.2/{asset}"

        def installed():
            launcher = self.root / "home/.local/bin/cargo-llvm-cov"
            launcher.parent.mkdir(parents=True, exist_ok=True)
            launcher.write_text("#!/bin/sh\n")
            launcher.chmod(0o755)
            state = self.root / "home/.local/state/dl/cargo-llvm-cov"
            state.parent.mkdir(parents=True, exist_ok=True)
            state.write_text("0.9.2\n")

        current = self.compare(["cargo-llvm-cov"], [(installed, 0)])
        self.assertIn("· cargo-llvm-cov is current (0.9.2)", current[0]["stdout"])
        mismatch = self.compare(["cargo-llvm-cov"], [(lambda: self.put(url, tar_gz({"cargo-llvm-cov": b"x"})), 1)])
        self.expect_failure(mismatch[0], f"{asset} checksum mismatch")
        self.assertEqual(mismatch[0]["stdout"][0], f"↓ Downloading {asset} ...")
        absent = self.compare(["cargo-llvm-cov"], [(lambda: None, 1)])
        self.expect_failure(absent[0], f"{asset} download failed")

    def test_macos_only_tools_are_skipped_on_linux_like_python(self):
        self.use("linux")
        tools = ["mactop", "view", "bylaws"]
        steps = self.compare(tools, [(lambda: [self.release(tool) for tool in tools], 1)])
        self.assertEqual(self.states(steps[0]), ["failed"] * 3)
        details = {task["name"]: task["detail"] for task in steps[0]["report"]["tasks"]}
        self.assertEqual(sorted(details), sorted(f"tool:{tool}" for tool in tools))
        for tool in tools:
            self.assertIn(f"install {tool} skipped: no linux musl release is published", details[f"tool:{tool}"])
        self.assertEqual([name for name in steps[0]["home"] if name.startswith((".local/bin/", "Applications", "Library"))], [])
        self.assertEqual(steps[0]["commands"], [])

    def app_stubs(self):
        """Log `codesign`, `xattr` and `launchctl`; the app's `codesign` (`--force`) and `launchctl bootstrap` fail on request.

        A `codesign-hook` script runs inside the app's `codesign` with the stage path, a `launchctl-hook` script runs before a failing bootstrap, and a `bootstrap-once` marker makes only the first failing bootstrap fail.
        """
        self.app_signing = self.root / "app-signing-status"
        self.bootstrap = self.root / "bootstrap-status"
        self.bootstrap_once = self.root / "bootstrap-once"
        self.codesign_hook = self.root / "codesign-hook"
        self.launchctl_hook = self.root / "launchctl-hook"
        self._script("bin/codesign", f"#!/bin/sh\nprintf 'codesign %s\\n' \"$*\" >> '{self.commands}'\n"
                                     f"if [ \"$1\" = --force ]; then\n  (cd \"$4\" && find . -type f | sort | xargs cksum) >> '{self.commands}'\n"
                                     f"  [ ! -f '{self.codesign_hook}' ] || sh '{self.codesign_hook}' \"$4\"\n"
                                     f"  [ ! -f '{self.app_signing}' ] || exit \"$(cat '{self.app_signing}')\"\nfi\n")
        self._script("bin/launchctl", f"#!/bin/sh\nprintf 'launchctl %s\\n' \"$*\" >> '{self.commands}'\n"
                                      f"if [ \"$1\" = bootstrap ] && [ -f '{self.bootstrap}' ]; then\n  code=$(cat '{self.bootstrap}')\n"
                                      f"  [ ! -f '{self.launchctl_hook}' ] || sh '{self.launchctl_hook}'\n"
                                      f"  [ ! -f '{self.bootstrap_once}' ] || rm -f '{self.bootstrap}' '{self.bootstrap_once}'\n  exit \"$code\"\nfi\n")

    def serve_apps(self, *versions: tuple[str, str, str]):
        """Return a step that creates the applications directory and serves each (tool, tag, etag) release."""
        def prepare():
            (self.root / "home/Applications").mkdir(parents=True, exist_ok=True)
            for tool, tag, etag in versions:
                self.release(tool, tag=tag, etag=etag)
            for stub in (self.app_signing, self.bootstrap, self.bootstrap_once, self.codesign_hook, self.launchctl_hook):
                stub.unlink(missing_ok=True)
        return prepare

    def test_mactop_and_view_install_their_apps_like_python(self):
        self.app_stubs()
        apps = self.root / "home/Applications"
        agent = self.root / "home/Library/LaunchAgents/com.mactop.plist"
        uid = os.getuid()
        umask = os.umask(0)
        os.umask(umask)

        inodes: list[int] = []

        def lose_apps():
            shutil.rmtree(apps / "mactop.app")
            shutil.rmtree(apps / "View.app")
            inodes.append(agent.stat().st_ino)

        def upgrade():
            self.assertNotEqual(agent.stat().st_ino, inodes[-1], "the agent was rewritten in place")
            self.release("mactop", tag="v2", etag='"two"', tags=[("v2", "2026-02-01T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")])
            self.release("view", tag="v2", etag='"two"', tags=[("v2", "2026-02-01T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")])

        def lose_one():
            shutil.rmtree(apps / "View.app")

        steps = self.compare(["mactop", "view"], [(self.serve_apps(("mactop", "v1", '"one"'), ("view", "v1", '"one"')), 0), (lambda: None, 0),
                                                   (lose_apps, 0), (upgrade, 0), (lose_one, 0)])
        fresh, repeat, reinstalled, upgraded, partial = steps
        self.assertEqual(self.states(fresh), ["applied"] * 2)
        home = fresh["home"]
        self.assertEqual(home["Applications/mactop.app/Contents/MacOS/mactop"][1], 0o711)
        self.assertEqual(home["Applications/mactop.app/Contents/Info.plist"][1], 0o666 & ~umask)
        self.assertEqual(home["Applications/mactop.app"], ("dir", 0o700))
        self.assertEqual(home["Applications/mactop.app/Contents"], ("dir", 0o777 & ~umask))
        self.assertEqual(home["Library/LaunchAgents"], ("dir", 0o777 & ~umask))
        self.assertEqual(home["Library/LaunchAgents/com.mactop.plist"][0], "file")
        self.assertEqual([name for name in home if name.startswith("Applications/.")], [])
        claims = home[".local/state/sync/dl-owned"][2]
        for kind, path in (("D", apps / "mactop.app"), ("D", apps / "View.app"), ("F", agent), ("E", agent.parent), ("E", agent.parent.parent)):
            self.assertIn(f"{kind}\t{path}", claims)
        commands = fresh["commands"]
        domain = f"gui/{uid}"
        for expected in (f"launchctl bootout {domain} {agent}", f"launchctl bootstrap {domain} {agent}", f"launchctl kickstart -k {domain}/com.mactop"):
            self.assertEqual(commands.count(expected), 1)
        self.assertEqual(commands.count(f"codesign --force --sign - {apps}/.mactop.<stage>"), 1)
        self.assertEqual(commands.count(f"xattr -dr com.apple.quarantine {apps}/.view.<stage>"), 1)
        self.assertEqual([line for line in commands if "launchctl" in line],
                         [f"launchctl bootout {domain} {agent}", f"launchctl bootstrap {domain} {agent}", f"launchctl kickstart -k {domain}/com.mactop"])
        self.assertIn(f"↓ Installing {apps}/mactop.app ...", fresh["stdout"])
        self.assertIn(f"✓ Installed {apps}/View.app", fresh["stdout"])
        self.assertIn(f"✓ Loaded {agent}", fresh["stdout"])

        self.assertEqual(repeat["commands"], [])
        self.assertNotIn("Installing", "\n".join(repeat["stdout"]))
        self.assertEqual(repeat["home"], fresh["home"])

        self.assertEqual(reinstalled["home"][".local/state/sync/dl-owned"], fresh["home"][".local/state/sync/dl-owned"])
        self.assertIn(f"↓ Installing {apps}/mactop.app ...", reinstalled["stdout"])
        self.assertIn("· mactop is current (v1)", reinstalled["stdout"])
        self.assertEqual(len([line for line in reinstalled["commands"] if line.startswith("launchctl")]), 3)
        self.assertEqual(reinstalled["home"]["Applications/mactop.app/Contents/MacOS/mactop"], fresh["home"]["Applications/mactop.app/Contents/MacOS/mactop"])

        for tool, name in (("mactop", "mactop.app"), ("view", "View.app")):
            bundled = upgraded["home"][f"Applications/{name}/Contents/MacOS/{tool}"][2]
            self.assertEqual(bundled, hashlib.sha256(program(tool, "v2")).hexdigest())
            self.assertEqual(bundled, upgraded["home"][f".local/bin/{tool}"][2])
        self.assertEqual([name for name in upgraded["home"] if name.startswith("Applications/.")], [])
        self.assertEqual(upgraded["home"]["Library/LaunchAgents/com.mactop.plist"], fresh["home"]["Library/LaunchAgents/com.mactop.plist"])
        self.assertEqual([name for name in upgraded["home"] if name.startswith("Library/LaunchAgents/.")], [])

        self.assertEqual([line for line in partial["commands"] if line.startswith(("launchctl", "codesign --force"))], [f"codesign --force --sign - {apps}/.view.<stage>"])
        self.assertEqual(agent.read_text(), "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\"\n"
                         "  \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict>\n  <key>Label</key><string>com.mactop</string>\n"
                         f"  <key>ProgramArguments</key><array>\n    <string>{self.root}/home/.local/bin/mactop</string>\n  </array>\n"
                         "  <key>RunAtLoad</key><true/>\n</dict>\n</plist>\n")

    def hidden(self, step: dict[str, Any]) -> list[str]:
        """Staging, previous-bundle and temporary entries a run left beside the apps and the agent."""
        return [name for name in step["home"] if name.startswith(("Applications/.", "Library/LaunchAgents/."))]

    def app_files(self, step: dict[str, Any]) -> dict[str, tuple[Any, ...]]:
        return {name: entry for name, entry in step["home"].items() if name.startswith(("Applications", "Library"))}

    def test_unmanaged_apps_and_agents_are_refused_untouched_like_python(self):
        self.app_stubs()
        apps = self.root / "home/Applications"
        agent = self.root / "home/Library/LaunchAgents/com.mactop.plist"
        elsewhere = self.root / "elsewhere"
        mine = hashlib.sha256(b"mine").hexdigest()

        def serve():
            self.serve_apps(("mactop", "v1", '"one"'), ("view", "v1", '"one"'))()
            elsewhere.mkdir(exist_ok=True)
            (elsewhere / "Contents").mkdir(exist_ok=True)
            (elsewhere / "Contents/mine").write_text("mine")
            (elsewhere / "plist").write_text("mine")

        def bundles():
            serve()
            for name in ("mactop.app", "View.app"):
                (apps / name / "Contents").mkdir(parents=True)
                (apps / name / "Contents/mine").write_text("mine")

        def linked_app():
            serve()
            (apps / "mactop.app").symlink_to(elsewhere)
            (apps / "View.app").symlink_to(elsewhere)

        def plist():
            serve()
            agent.parent.mkdir(parents=True)
            agent.write_text("mine")

        def linked_plist():
            serve()
            agent.parent.mkdir(parents=True)
            agent.symlink_to(elsewhere / "plist")

        for name, prepare, tools in (("bundles", bundles, ["mactop", "view"]), ("symlinked apps", linked_app, ["mactop", "view"]),
                                     ("plist", plist, ["mactop"]), ("symlinked plist", linked_plist, ["mactop"])):
            with self.subTest(case=name):
                step = self.compare(tools, [(prepare, 1)])[0]
                self.assertEqual(self.states(step), ["failed"] * len(tools))
                for tool, detail in zip(tools, self.details(step)):
                    found = {"bundles": apps / ("mactop.app" if tool == "mactop" else "View.app"),
                             "symlinked apps": apps / ("mactop.app" if tool == "mactop" else "View.app"),
                             "plist": agent, "symlinked plist": agent}[name]
                    self.assertEqual(detail, f"RuntimeError: install {tool} skipped: existing {found} is not managed by sync")
                home = step["home"]
                self.assertEqual(step["commands"], [])
                self.assertEqual(self.hidden(step), [])
                self.assertNotIn(".local/state/sync/dl-owned", home)
                for tool in tools:
                    self.assertNotIn(f".local/bin/{tool}", home)
                if name == "bundles":
                    for app in ("mactop.app", "View.app"):
                        self.assertEqual(home[f"Applications/{app}/Contents/mine"], ("file", 0o644, mine))
                        self.assertEqual([entry for entry in home if entry.startswith(f"Applications/{app}/")], [f"Applications/{app}/Contents", f"Applications/{app}/Contents/mine"])
                elif name == "symlinked apps":
                    self.assertEqual(home["Applications/mactop.app"], ("link", str(elsewhere)))
                    self.assertEqual(home["Applications/View.app"], ("link", str(elsewhere)))
                    self.assertEqual((elsewhere / "Contents/mine").read_text(), "mine")
                elif name == "plist":
                    self.assertEqual(home["Library/LaunchAgents/com.mactop.plist"], ("file", 0o644, mine))
                    self.assertNotIn("Applications/mactop.app", home)
                else:
                    self.assertEqual(home["Library/LaunchAgents/com.mactop.plist"], ("link", str(elsewhere / "plist")))
                    self.assertEqual((elsewhere / "plist").read_text(), "mine")
                    self.assertNotIn("Applications/mactop.app", home)

    def test_recorded_apps_upgrade_and_changed_ones_are_refused_like_python(self):
        self.app_stubs()
        apps = self.root / "home/Applications"
        agent = self.root / "home/Library/LaunchAgents/com.mactop.plist"
        state = self.root / "home/.local/state/sync"
        tags = [("v2", "2026-02-01T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")]

        def upgrade():
            self.release("mactop", tag="v2", etag='"two"', tags=tags)
            self.release("view", tag="v2", etag='"two"', tags=tags)

        def before_manifest():
            (state / "dl-owned.verified.json").unlink()
            (apps / "mactop.app/Contents/old").write_text("old")
            (apps / "View.app/Contents/old").write_text("old")
            agent.write_text("old agent")
            upgrade()

        steps = self.compare(["mactop", "view"], [(self.serve_apps(("mactop", "v1", '"one"'), ("view", "v1", '"one"')), 0), (before_manifest, 0)])
        legacy = steps[1]["home"]
        self.assertEqual(self.states(steps[1]), ["applied"] * 2)
        self.assertEqual([name for name in legacy if name.endswith(("/old", "dl-owned.verified.json"))], [".local/state/sync/dl-owned.verified.json"])
        self.assertEqual(legacy["Library/LaunchAgents/com.mactop.plist"], steps[0]["home"]["Library/LaunchAgents/com.mactop.plist"])
        self.assertEqual(legacy["Applications/View.app/Contents/MacOS/view"][2], hashlib.sha256(program("view", "v2")).hexdigest())

        def edit_app():
            (apps / "mactop.app/Contents/mine").write_text("mine")
            upgrade()

        def edit_agent():
            agent.write_text("mine")
            upgrade()

        for name, edit, refused in (("app", edit_app, "mactop.app"), ("agent", edit_agent, "com.mactop.plist")):
            with self.subTest(changed=name):
                steps = self.compare(["mactop"], [(self.serve_apps(("mactop", "v1", '"one"')), 0), (edit, 1)])
                self.expect_failure(steps[1], "install mactop skipped: existing ")
                self.assertTrue(self.details(steps[1])[0].endswith(f"{refused} is not managed by sync"))
                self.assertEqual(self.app_files(steps[1]).keys() - {"Applications/mactop.app/Contents/mine"}, self.app_files(steps[0]).keys())
                self.assertEqual(steps[1]["home"][".local/bin/mactop"], steps[0]["home"][".local/bin/mactop"])
                self.assertEqual(steps[1]["commands"], [])
                self.assertEqual(self.hidden(steps[1]), [])

    def test_recorded_links_and_unrecorded_apps_beside_other_records_are_refused_like_python(self):
        self.app_stubs()
        apps = self.root / "home/Applications"
        state = self.root / "home/.local/state/sync"
        elsewhere = self.root / "elsewhere"

        def linked():
            (state / "dl-owned.verified.json").unlink()
            shutil.rmtree(apps / "mactop.app")
            elsewhere.mkdir(exist_ok=True)
            (elsewhere / "kept").write_text("kept")
            (apps / "mactop.app").symlink_to(elsewhere)
            self.release("mactop", tag="v2", etag='"two"', tags=[("v2", "2026-02-01T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")])

        steps = self.compare(["mactop"], [(self.serve_apps(("mactop", "v1", '"one"')), 0), (linked, 1)])
        self.assertTrue(self.details(steps[1])[0].endswith("mactop.app is not managed by sync"))
        self.assertEqual(steps[1]["home"]["Applications/mactop.app"], ("link", str(elsewhere)))
        self.assertEqual((elsewhere / "kept").read_text(), "kept")

        def beside():
            self.serve_apps(("mactop", "v1", '"one"'))()
            (apps / "mactop.app/Contents").mkdir(parents=True)
            (apps / "mactop.app/Contents/mine").write_text("mine")
            state.mkdir(parents=True)
            (state / "dl-owned").write_text(f"F\t{self.root}/home/.local/bin/other\n")

        step = self.compare(["mactop"], [(beside, 1)])[0]
        self.assertTrue(self.details(step)[0].endswith("mactop.app is not managed by sync"))
        self.assertEqual(step["home"]["Applications/mactop.app/Contents/mine"][0], "file")
        self.assertEqual(step["commands"], [])

    def test_rollback_failures_are_appended_to_the_original_like_python(self):
        self.app_stubs()
        agent = self.root / "home/Library/LaunchAgents/com.mactop.plist"
        domain = f"gui/{os.getuid()}"
        tags = [("v2", "2026-02-01T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")]

        def v2():
            self.serve_apps(("mactop", "v2", '"two"'))()
            self.release("mactop", tag="v2", etag='"two"', tags=tags)
            self.bootstrap.write_text("5")

        steps = self.compare(["mactop"], [(self.serve_apps(("mactop", "v1", '"one"')), 0), (v2, 1)])
        installed, failed = steps
        command = f"command failed (5): launchctl bootstrap {domain} {agent}"
        self.assertEqual(self.details(failed), [f"InstallError: {command}; rollback failed: {command}"])
        self.assertEqual(self.app_files(failed), self.app_files(installed))
        self.assertEqual(self.hidden(failed), [])
        self.assertEqual([line for line in failed["commands"] if line.startswith("launchctl")],
                         [f"launchctl bootout {domain} {agent}", f"launchctl bootstrap {domain} {agent}",
                          f"launchctl bootout {domain}/com.mactop", f"launchctl bootstrap {domain} {agent}"])

    def test_an_unmanaged_app_that_appears_during_signing_survives_like_python(self):
        self.app_stubs()
        apps = self.root / "home/Applications"
        agent = self.root / "home/Library/LaunchAgents/com.mactop.plist"
        mine = hashlib.sha256(b"mine").hexdigest()
        tags = [("v2", "2026-02-01T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")]

        def hook(script: str):
            self.codesign_hook.write_text(script)

        appear = f"mkdir -p '{apps}/mactop.app/Contents' && printf mine > '{apps}/mactop.app/Contents/mine'\n"
        replace = f"rm -rf '{apps}/mactop.app' && " + appear
        plist = f"mkdir -p '{agent.parent}' && printf mine > '{agent}'\n"

        def first(script: str):
            def prepare():
                self.serve_apps(("mactop", "v1", '"one"'))()
                hook(script)
            return prepare

        def upgrade():
            self.serve_apps(("mactop", "v2", '"two"'))()
            self.release("mactop", tag="v2", etag='"two"', tags=tags)
            hook(replace)

        for name, steps, index, survivor in (
                ("new app", [(first(appear), 1)], 0, "Applications/mactop.app/Contents/mine"),
                ("replaced app", [(self.serve_apps(("mactop", "v1", '"one"')), 0), (upgrade, 1)], 1, "Applications/mactop.app/Contents/mine"),
                ("new plist", [(first(plist), 1)], 0, "Library/LaunchAgents/com.mactop.plist")):
            with self.subTest(case=name):
                step = self.compare(["mactop"], steps)[index]
                self.assertTrue(self.details(step)[0].endswith("is not managed by sync"), self.details(step))
                self.assertEqual(self.hidden(step), [])
                self.assertEqual(step["home"][survivor], ("file", 0o644, mine))
                if name != "new plist":
                    self.assertEqual([entry for entry in step["home"] if entry.startswith("Applications/mactop.app/")],
                                     ["Applications/mactop.app/Contents", "Applications/mactop.app/Contents/mine"])
                else:
                    self.assertNotIn("Applications/mactop.app", step["home"])
                self.assertEqual([line for line in step["commands"] if line.startswith("launchctl")], [])

    def thaw(self):
        if sys.platform == "darwin":
            subprocess.run(["chflags", "-R", "nouchg", str(self.root / "home")], check=False, capture_output=True)
        subprocess.run(["chmod", "-R", "u+w", str(self.root / "home")], check=False, capture_output=True)

    def compare_frozen(self, tools: list[str], steps) -> list[list[dict[str, Any]]]:
        """Run steps that leave immutable or unwritable files, thaw them, and check each observation apart from error text."""
        self.addCleanup(self.thaw)
        outcome = self.trace(self.fixture.executor, tools, steps)
        self.thaw()
        for step in outcome:
            kept = self.recorded(step)
            report = {**kept["report"], "tasks": [{key: value for key, value in task.items() if key != "detail"} for task in kept["report"]["tasks"]]}
            self.fixture.check({**kept, "report": report, "stderr": []})
        return [outcome]

    @unittest.skipUnless(sys.platform == "darwin", "only macOS lets an unprivileged user fail a same-directory rename: chflags uchg; "
                         "Linux chattr +i needs CAP_LINUX_IMMUTABLE")
    def test_a_swap_that_fails_restores_the_previous_app_like_python(self):
        self.app_stubs()
        tags = [("v2", "2026-02-01T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")]

        def blocked():
            self.serve_apps(("mactop", "v2", '"two"'))()
            self.release("mactop", tag="v2", etag='"two"', tags=tags)
            self.codesign_hook.write_text('chflags uchg "$1"\n')

        outcomes = self.compare_frozen(["mactop"], [(self.serve_apps(("mactop", "v1", '"one"')), 0), (blocked, 1)])
        for installed, failed in outcomes:
            self.assertEqual(self.states(failed), ["failed"])
            self.assertIn("Operation not permitted", self.details(failed)[0])
            self.assertNotIn("rollback failed", self.details(failed)[0])
            self.assertEqual({name: entry for name, entry in self.app_files(failed).items() if "/.mactop" not in name},
                             self.app_files(installed))
            self.assertEqual([name for name in self.hidden(failed) if "/." in name and not name.startswith("Applications/.mactop.<stage>")], [])

    @unittest.skipIf(os.geteuid() == 0, "root removes entries from unwritable directories")
    def test_a_new_bundle_that_cannot_be_removed_is_reported_like_python(self):
        self.app_stubs()
        apps = self.root / "home/Applications"
        agent = self.root / "home/Library/LaunchAgents/com.mactop.plist"
        domain = f"gui/{os.getuid()}"
        tags = [("v2", "2026-02-01T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")]

        def stuck():
            self.serve_apps(("mactop", "v2", '"two"'))()
            self.release("mactop", tag="v2", etag='"two"', tags=tags)
            self.bootstrap.write_text("5")
            self.bootstrap_once.write_text("")
            self.launchctl_hook.write_text(f"chmod -R a-w '{apps}/mactop.app'\n")

        outcomes = self.compare_frozen(["mactop"], [(self.serve_apps(("mactop", "v1", '"one"')), 0), (stuck, 1)])
        command = f"command failed (5): launchctl bootstrap {domain} {agent}"
        expected = (f"InstallError: {command}; rollback failed: cannot remove {apps}/mactop.app: "
                    f"Permission denied (os error 13); previous bundle is at {apps}/.mactop-previous.<stage>")
        for installed, failed in outcomes:
            self.assertEqual(self.details(failed), [expected])
            self.assertEqual(failed["home"]["Library/LaunchAgents/com.mactop.plist"], installed["home"]["Library/LaunchAgents/com.mactop.plist"])
            self.assertIn("Applications/.mactop-previous.<stage>/Contents/MacOS/mactop", failed["home"])

    def test_app_failures_clean_up_restore_and_retry_like_python(self):
        self.app_stubs()
        apps = self.root / "home/Applications"
        agent = self.root / "home/Library/LaunchAgents/com.mactop.plist"
        domain = f"gui/{os.getuid()}"
        tags = [("v2", "2026-02-01T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")]
        failures = (("mactop", "codesign", "app_signing", "7", "InstallError: command failed (7): codesign --force --sign - "),
                    ("view", "codesign", "app_signing", "7", "InstallError: command failed (7): codesign --force --sign - "),
                    ("mactop", "bootstrap", "bootstrap", "5", "InstallError: command failed (5): launchctl bootstrap "))
        for tool, name, flag, code, message in failures:
            name_app = "mactop.app" if tool == "mactop" else "View.app"
            with self.subTest(tool=tool, failure=name, installed="first"):
                def broken(flag=flag, code=code, tool=tool):
                    self.serve_apps((tool, "v1", '"one"'))()
                    getattr(self, flag).write_text(code)

                def fixed(flag=flag):
                    getattr(self, flag).unlink()

                steps = self.compare([tool], [(broken, 1), (lambda: None, 1), (fixed, 0), (lambda: None, 0)])
                for step in steps[:2]:
                    self.expect_failure(step, message)
                    self.assertEqual(self.hidden(step), [])
                    self.assertEqual(self.app_files(step).keys() - {"Applications", "Library", "Library/LaunchAgents"}, set())
                    self.assertTrue((self.root / f"home/.local/bin/{tool}").exists())
                    self.assertNotIn(".local/state/sync/dl-owned", step["home"])
                for step in steps[:2]:
                    self.assertIn(f"↓ Installing {apps}/{name_app} ...", step["stdout"])
                if name == "bootstrap":
                    self.assertEqual([line for line in steps[0]["commands"] if line.startswith("launchctl")],
                                     [f"launchctl bootout {domain} {agent}", f"launchctl bootstrap {domain} {agent}", f"launchctl bootout {domain}/com.mactop"])
                self.assertEqual(steps[2]["home"][f"Applications/{name_app}"], ("dir", 0o700))
                self.assertEqual(self.states(steps[2]), ["applied"])
                self.assertEqual(self.hidden(steps[2]), [])
                self.assertIn(f"· {tool} is current (v1)", steps[3]["stdout"])
                self.assertEqual(steps[3]["commands"], [])

            with self.subTest(tool=tool, failure=name, installed="upgrade"):
                def v1(tool=tool):
                    self.serve_apps((tool, "v1", '"one"'))()

                def broken(flag=flag, code=code, tool=tool, name=name):
                    self.serve_apps((tool, "v2", '"two"'))()
                    self.release(tool, tag="v2", etag='"two"', tags=tags)
                    getattr(self, flag).write_text(code)
                    if name == "bootstrap":
                        self.bootstrap_once.write_text("")

                def fixed(flag=flag):
                    getattr(self, flag).unlink(missing_ok=True)

                steps = self.compare([tool], [(v1, 0), (broken, 1), (fixed, 0), (lambda: None, 0)])
                installed, failed, retried, repeated = steps
                self.expect_failure(failed, message)
                self.assertNotIn("rollback failed", self.details(failed)[0])
                self.assertEqual(self.hidden(failed), [])
                self.assertEqual(self.app_files(failed), self.app_files(installed))
                self.assertEqual(failed["home"][f".local/bin/{tool}"][2], hashlib.sha256(program(tool, "v2")).hexdigest())
                self.assertEqual(failed["home"][".local/state/sync/dl-owned"], installed["home"][".local/state/sync/dl-owned"])
                if name == "bootstrap":
                    self.assertEqual([line for line in failed["commands"] if line.startswith("launchctl")],
                                     [f"launchctl bootout {domain} {agent}", f"launchctl bootstrap {domain} {agent}",
                                      f"launchctl bootout {domain}/com.mactop", f"launchctl bootstrap {domain} {agent}"])
                self.assertEqual(self.states(retried), ["applied"])
                self.assertEqual(self.hidden(retried), [])
                self.assertEqual(retried["home"][f"Applications/{name_app}/Contents/MacOS/{tool}"][2], hashlib.sha256(program(tool, "v2")).hexdigest())
                self.assertIn(f"· {tool} is current (v2)", repeated["stdout"])
                self.assertNotIn(f"↓ Installing {apps}/{name_app} ...", repeated["stdout"])
                self.assertEqual(repeated["commands"], [])


def load_tests(loader, standard_tests, pattern):
    """Run only this module's tests, not the inherited integration tests."""
    names = [name for name in vars(XshReleaseToolsTests) if name.startswith("test_")]
    return unittest.TestSuite(loader.loadTestsFromName(name, XshReleaseToolsTests) for name in names)


if __name__ == "__main__":
    unittest.main()
