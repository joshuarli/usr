"""The XSH Pi release installer on disposable homes, over a served fake pi-build release, offline, replayed against fixtures recorded from Python sync."""

from __future__ import annotations

import hashlib
import io
import json
import lzma
import os
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import unittest
from collections.abc import Callable
from pathlib import Path
from typing import Any, TypedDict, Unpack, override

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_xsh_tools_node as node_tests  # noqa: E402
import xsh_prepared  # noqa: E402

PACKAGES = {"@earendil-works/pi-coding-agent": "1.10.0", "pi-subagents": "0.90.0", "pi-muse-subscription": "0.1.0",
            "pi-devin-local": "0.4.2"}
KEYS = {("darwin", "arm64"): "darwin-arm64", ("linux", "x86_64"): "linux-x64", ("linux", "aarch64"): "linux-arm64"}
TRIPLES = {"darwin-arm64": "aarch64-apple-darwin", "linux-x64": "x86_64-unknown-linux-musl", "linux-arm64": "aarch64-unknown-linux-musl"}
HOST = KEYS.get(("darwin" if sys.platform == "darwin" else "linux", os.uname().machine))
URL = "https://pi.example.test/release/"
REVISION = "8" * 40
LEGACY = ".usr-pi-runtime.json"
RECEIPT_FILE = re.compile(r'("([^"]+)": \{"mode": \d+, "sha256": ")([0-9a-f]{64})("\})')
BRIDGE_CONFIG = {"claude-mcp-owner.json": ".claude.json", "pi-mcp-owner.json": ".pi/agent/mcp.json"}


class ReleaseOptions(TypedDict, total=False):
    members: dict[str, bytes | None] | None
    profile: str
    version: str
    revision: str
    url: str
    raw: bytes | None
    modes: dict[str, int] | None
    pin: dict[str, object] | None
    provenance: dict[str, object] | None
    sums: str | None
    provenance_entry: dict[str, object] | None
    provenance_raw: bytes | None
    serve: bool
    serve_archive: bytes | None
    pinned: bytes | None
    drop: tuple[str, ...]


class ReleaseEntry(TypedDict):
    archive: str
    sha256: str
    bytes: int


class ReleaseParts(TypedDict):
    entry: ReleaseEntry
    archive: str
    body: bytes
    pin: dict[str, object]


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def pack(members: dict[str, bytes | None], modes: dict[str, int] | None = None) -> bytes:
    """A tar.xz of regular files (`bytes`), directories (`None`), `link:NAME=TARGET`, `hard:NAME=TARGET` and `fifo:NAME` keys."""
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:xz") as bundle:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.mode = (modes or {}).get(name, 0o755 if data is None else 0o644)
            if data is None:
                info.type = tarfile.DIRTYPE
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


def tar_bytes(members: dict[str, bytes | None]) -> bytes:
    """An uncompressed tar of regular files and directories."""
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:") as bundle:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            if data is None:
                info.type = tarfile.DIRTYPE
                bundle.addfile(info)
            else:
                info.size = len(data)
                bundle.addfile(info, io.BytesIO(data))
    return buffer.getvalue()


def closure(profile: str = "headless-usr", **changes: bytes | None) -> dict[str, bytes | None]:
    """The members of a Pi closure: package manifests at the pinned versions plus the entry points the profile needs."""
    members: dict[str, bytes | None] = {"node_modules": None}
    for name, version in PACKAGES.items():
        members[f"node_modules/{name}/package.json"] = json.dumps({"name": name, "version": version}).encode()
    members["node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"] = b"cli\n"
    members["node_modules/pi-subagents/index.ts" if profile == "full" else "node_modules/pi-subagents/index.js"] = b"subagents\n"
    members["node_modules/pi-muse-subscription/src/index.js"] = b"muse\n"
    members["node_modules/pi-devin-local/extensions/index.js"] = b"devin\n"
    members["node_modules/.bin/pi"] = b"#!/bin/sh\n"
    return {**members, **{f"node_modules/{name}": body for name, body in changes.items()}}


class XshPiToolsTests(node_tests.XshNodeToolsTests):
    """`sync tools pi` through the public launcher on reset homes: every observable effect is checked against the fixtures in
    `tools/sync/fixtures/test_xsh_tools_pi`."""

    maxDiff = None

    @override
    def setUp(self) -> None:
        super().setUp()
        if HOST is None:
            self.skipTest("no Pi release target for this host")
        self.key = HOST
        self.pin_file = self.root / "pin.json"
        self.agent = self.root / "pi-agent"
        for env in (self.env, self.xsh_env):
            env.update(USR_PI_RUNTIME_PIN=str(self.pin_file), PI_CODING_AGENT_DIR=str(self.agent))
        self.pristine["sync_pi.xsh"] = (self.root / "tools/sync/sync_pi.xsh").read_text()
        self.parts: ReleaseParts

    @override
    def read_file(self, path: Path) -> bytes | None:
        """Keep the validity of receipt and MCP ownership fingerprints tied to paths inside the test root."""
        data = super().read_file(path)
        if data is not None and path.name in BRIDGE_CONFIG:
            owner = json.loads(data)
            config = self.root / "home" / BRIDGE_CONFIG[path.name]
            entry = json.loads(config.read_text())["mcpServers"]["pi-subagent-bridge"]
            fingerprint = digest(json.dumps(entry, sort_keys=True, separators=(",", ":")).encode())
            owner["fingerprint"] = "current" if owner["fingerprint"] == fingerprint else "stale"
            return (json.dumps(owner, sort_keys=True) + "\n").encode()
        if data is None or path.name != ".usr-pi-release.json":
            return data

        def verdict(found: re.Match[str]) -> str:
            member = path.parent / found[2]
            current = member.is_file() and digest(member.read_bytes()) == found[3]
            prefix, suffix = found.group(1, 4)
            assert isinstance(prefix, str) and isinstance(suffix, str)
            return prefix + ("current" if current else "stale") + suffix

        return RECEIPT_FILE.sub(verdict, data.decode()).encode()

    def normalize(self, text: str) -> str:
        text = super().normalize(text).replace("(fixture status)", "(Not Found)")
        return re.sub(r"\.(download|stage|receipt)-[0-9a-z_]{6,}", r".\1-<stage>", text)

    def pin_release(self, members: dict[str, bytes | None] | None = None, *, profile: str = "headless-usr", version: str = "1.10.0",
                    revision: str = REVISION, url: str = URL, raw: bytes | None = None, modes: dict[str, int] | None = None,
                    pin: dict[str, object] | None = None, provenance: dict[str, object] | None = None, sums: str | None = None,
                    provenance_entry: dict[str, object] | None = None, provenance_raw: bytes | None = None,
                    serve: bool = True, serve_archive: bytes | None = None, pinned: bytes | None = None, drop: tuple[str, ...] = ()) -> ReleaseParts:
        """Write the pin the executor reads and serve its release, with each part replaceable to break one check."""
        body = pinned if pinned is not None else (raw if raw is not None else pack(
            {name: data for name, data in (members or closure(profile)).items() if name not in drop}, modes))
        archive = f"pi-{profile}-{version}-{TRIPLES[self.key]}.tar.xz"
        entry: ReleaseEntry = {"archive": archive, "sha256": digest(body), "bytes": len(body)}
        target: dict[str, object] = {"target": TRIPLES[self.key], "profile": profile, **entry}
        target.update(provenance_entry or {})
        document: dict[str, object] = {"schema": 1, "builder_revision": revision, "version": version, "targets": {TRIPLES[self.key]: target}}
        document.update(provenance or {})
        provenance_bytes = provenance_raw if provenance_raw is not None else json.dumps(document).encode()
        wanted: dict[str, object] = {"schema": 1, "release_url": url, "builder_revision": revision, "profile": profile, "version": version,
                                     "provenance_sha256": digest(provenance_bytes), "targets": {self.key: entry}}
        wanted.update(pin or {})
        for env in (self.env, self.xsh_env):
            env["USR_PI_RUNTIME_PIN"] = str(self.pin_file)
        if self.pin_file.is_dir():
            shutil.rmtree(self.pin_file)
        self.pin_file.write_text(json.dumps(wanted, indent=2))
        served = serve_archive if serve_archive is not None else body
        sums_text = sums if sums is not None else f"{entry['sha256']}  {archive}\n"
        if serve:
            base = url.rstrip("/") + "/"
            self.offer({base + "provenance.json": self.release_file("provenance.json", provenance_bytes),
                        base + "SHA256SUMS": self.release_file("SHA256SUMS", sums_text.encode()),
                        base + archive: self.release_file(archive, served)})
        self.parts = {"entry": entry, "archive": archive, "body": body, "pin": wanted}
        return self.parts

    def ready(self, **options: Unpack[ReleaseOptions]) -> None:
        """A managed Node.js is selected and a release is served, so only the pi task has work."""
        self.current_node()
        self.pin_release(**options)

    def prepared(self, **options: Unpack[ReleaseOptions]) -> Callable[[], None]:
        return lambda: self.ready(**options)

    def sha(self) -> str:
        return self.parts["entry"]["sha256"]

    def legacy_runtime(self, *, stamp: bool = True, launcher: bool = True) -> Path:
        directory = self.root / "home/.local/share/pi"
        (directory / "bin").mkdir(parents=True)
        if stamp:
            (directory / LEGACY).write_text("{}")
        if launcher:
            (directory / "bin/pi").write_text("#!/bin/sh\n")
        return directory

    def test_install_repeat_and_heal_match_python(self):
        self.pin_release()
        sha = self.sha()
        installed, current, healed = self.journey([(("pi",), 0), (("pi",), 0),
                                                   lambda: (self.root / "home/.local/bin/pi").unlink(), (("pi",), 0)], self.prepared())
        archive = self.parts["archive"]
        self.assertEqual([task["state"] for step in (installed, current, healed) for task in step["report"] if task["name"] == "tool:pi"],
                         ["applied", "current", "applied"])
        self.assertEqual([line for line in installed["stdout"] if "Pi" in line],
                         [f"↓ Installing Pi runtime {archive} from {URL} ...",
                          "✓ Installed Pi CLI, SDK and subagents from the pinned release (no npm)"])
        self.assertEqual(installed["stderr"], [])
        self.assertIn("· pi is current (pinned release; no npm)", current["stdout"])
        release = f".local/share/pi-runtime/releases/{sha}"
        tree = installed["tree"]
        self.assertEqual(tree[".local/bin/pi"], ("link", "<root>/home/.local/share/pi-runtime/current/bin/pi"))
        self.assertEqual(tree[".local/share/pi-runtime/current"], ("link", f"releases/{sha}"))
        self.assertEqual(tree[".local/state/dl/pi"][0], "file")
        self.assertEqual(tree[f"{release}/bin/pi"][1], 0o755)
        self.assertEqual(tree[f"{release}/.usr-pi-release.json"][1], 0o644)
        self.assertEqual(tree[".local/share/pi-runtime/.usr-pi-releases"][0], "file")
        self.assertEqual(tree[".local/share/pi-runtime.install.lock"][0], "file")
        self.assertEqual(tree[f".cache/usr/pi-releases/{sha}.tar.xz"][0], "file")
        self.assertEqual(tree[f"{release}/node_modules/pi-subagents/index.js"], ("file", 0o644, digest(b"subagents\n")))
        self.assertEqual(healed["tree"][".local/bin/pi"], tree[".local/bin/pi"])
        for outcome in (installed, healed):
            self.assertIn("D\t<root>/home/.local/share/pi-runtime", outcome["ownership"][0])
            self.assertIn("F\t<root>/home/.local/bin/pi", outcome["ownership"][0])
            self.assertIn("F\t<root>/home/.local/state/dl/pi", outcome["ownership"][0])
        self.assertIn("D\t<root>/home/.cache/usr/pi-releases", installed["ownership"][0])

    @unittest.skipUnless(sys.platform == "linux", "requires Linux set-group-ID inheritance")
    def test_release_directories_keep_the_set_group_id_bit_their_home_passes_down_like_python(self):
        """On an adduser home (2755) every Pi release directory keeps the inherited bit, so modes, receipts and fingerprints match."""
        self.setgid_home()
        self.pin_release()
        tree = self.journey([(("pi",), 0)], self.prepared())[0]["tree"]
        released = [name for name in tree if name.startswith(".local/share/pi-runtime/releases/") and tree[name][0] == "dir"]
        self.assertTrue(any("/node_modules/" in name for name in released), released)
        home = self.root / "home"
        bits = {name: oct(stat.S_IMODE((home / name).stat().st_mode)) for name in released}
        self.fixture.check(bits)
        self.assertEqual({name: mode for name, mode in bits.items() if not int(mode, 8) & stat.S_ISGID}, {})

    def test_receipt_and_launcher_bytes_match_python(self):
        self.pin_release()
        self.reset_home()
        (self.root / "home/.local/bin").mkdir(parents=True, exist_ok=True)
        self.ready()
        self.sync_with("xsh", "tools", "pi", "--json")
        release = self.root / "home/.local/share/pi-runtime/releases" / self.sha()
        receipt_path = release / ".usr-pi-release.json"
        receipt_bytes, launcher_bytes = receipt_path.read_bytes(), (release / "bin/pi").read_bytes()
        normalized = self.read_file(receipt_path)
        assert normalized is not None
        self.fixture.check({"receipt": normalized.decode(), "launcher": launcher_bytes.decode()})
        receipt = json.loads(receipt_bytes)
        self.assertEqual(sorted(receipt), ["files", "pin", "target"])
        self.assertIn(b'"files": {"bin/pi": {"mode": 493, "sha256": "', receipt_bytes)
        self.assertEqual(receipt["pin"], self.parts["pin"])
        text = launcher_bytes.decode()
        self.assertTrue(text.startswith("#!/bin/sh\n# Bundled in usr;"))
        self.assertIn("export PI_OFFLINE=1 PI_SKIP_VERSION_CHECK=1\n", text)
        self.assertIn(' "$@"\nfi\nexec node ', text)

    def test_uninstall_removes_every_managed_path_after_python_runs_and_companions_write_the_cache(self):
        for relative in ("host/alpine/tools-server.txt", "host/macos/Brewfile"):
            (self.root / relative).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(Path(__file__).resolve().parents[2] / relative, self.root / relative)
        self._script("bin/brew", "#!/bin/sh\nexit 1\n")
        self.pin_release()
        self.reset_home()
        (self.root / "home/.local/bin").mkdir(parents=True, exist_ok=True)
        self.ready()
        self.sync_with("xsh", "tools", "python3")
        self.sync_with("xsh", "tools", "pi")
        home = self.root / "home"
        payload = (home / ".local/bin/python3.15").resolve().parent.parent
        (payload / "bin/__pycache__").mkdir()
        (payload / "bin/__pycache__/site.cpython-315.pyc").write_bytes(b"written by running python3")
        cache = home / ".cache/usr/pi-releases"
        (cache / "companions-mcp.tar.xz").write_bytes(b"archive another tool cached")
        (cache / "SHA256SUMS").write_text("sums another tool wrote\n")
        recorded = [line.split("\t", 1) for line in (home / ".local/state/sync/dl-owned").read_text().splitlines()]
        self.assertIn(["D", str(cache)], recorded)
        self.assertIn(["D", str(payload)], recorded)
        xsh_prepared.verify(self.xsh_env, self.root)
        doctor = subprocess.run(["sh", str(self.root / "sync"), "doctor"], env=self.xsh_env, cwd=self.root, text=True, capture_output=True, timeout=300)
        self.assertIn("ok: uninstall would remove every recorded path (0 drifted, 0 unverified)", doctor.stdout)
        self.sync_with("xsh", "uninstall")
        self.assertEqual([path for kind, path in recorded if kind != "E" and (Path(path).is_symlink() or Path(path).exists())], [])
        self.assertFalse((home / ".local/state/sync/dl-owned").exists())

    @unittest.skipIf(xsh_prepared.updating(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        name = "XshPiToolsTests.test_install_repeat_and_heal_match_python.json"
        recorded = json.loads(self.fixture.reference(name).read_text())[0]
        directory = self.root / "corrupted"
        directory.mkdir()
        self.pin_release()

        recorded["tree"]["extra"] = "unexpected entry"
        (directory / self.fixture.path.name).write_text(json.dumps([recorded]))
        self.fixture = xsh_prepared.Fixture(self, self.root, directory)
        with self.assertRaisesRegex(self.failureException, "observation 1 of"):
            self.journey([(("pi",), 0)], self.prepared())

    def test_full_profile_modes_and_links_match_python(self):
        modes = {"node_modules/pi-subagents/index.ts": 0, "node_modules/pi-devin-local/extensions/index.js": 0o4755,
                 "node_modules/pi-muse-subscription/src/index.js": 0o600}
        members = {**closure("full"), "node_modules/emptydir": None, "link:node_modules/pi-subagents/alias.ts=index.ts": b""}
        self.pin_release(profile="full", modes=modes, members=members)
        outcome = self.journey([(("pi",), 0)], self.prepared(profile="full", modes=modes, members=members))[0]
        tree = outcome["tree"]
        release = f".local/share/pi-runtime/releases/{self.sha()}"
        self.assertEqual(tree[f"{release}/node_modules/pi-subagents/index.ts"][1], 0o644)
        self.assertEqual(tree[f"{release}/node_modules/pi-devin-local/extensions/index.js"][1], 0o755)
        self.assertEqual(tree[f"{release}/node_modules/pi-muse-subscription/src/index.js"][1], 0o600)
        self.assertEqual(tree[f"{release}/node_modules/emptydir"][0], "dir")
        self.assertEqual(tree[f"{release}/node_modules/pi-subagents/alias.ts"], ("link", "index.ts"))
        self.assertEqual(tree[release][1], tree[f"{release}/node_modules"][1])

    def test_paths_that_need_shell_quoting_match_python(self):
        data = self.root / "home/odd data/it's"
        for env in (self.env, self.xsh_env):
            env["XDG_DATA_HOME"] = str(data)

        def prepare():
            self.pin_release()
            release = data / "nodejs" / self.release("new")
            for name, body in self.node_scripts(self.node_version, "11.1.0").items():
                (release / name).parent.mkdir(parents=True, exist_ok=True)
                (release / name).write_bytes(body)
                (release / name).chmod(0o755)
            (data / "nodejs/current").symlink_to(release)
            for name in ("node", "npm", "npx"):
                (self.root / "home/.local/bin" / name).symlink_to(data / "nodejs/current/bin" / name)

        self.pin_release()
        outcome = self.journey([(("pi",), 0)], prepare)[0]
        launcher = data / "pi-runtime/releases" / self.sha() / "bin/pi"
        self.assertIn("'\"'\"'", launcher.read_text())
        self.assertEqual(outcome["report"][-1]["state"], "applied")

    def test_unchanged_install_does_not_touch_the_receipt(self):
        self.pin_release()
        marks: list[int] = []

        def receipt() -> Path:
            return self.root / "home/.local/share/pi-runtime/releases" / self.sha() / ".usr-pi-release.json"

        self.journey([(("pi",), 0), lambda: marks.append(receipt().stat().st_mtime_ns), (("pi",), 0),
                      lambda: marks.append(receipt().stat().st_mtime_ns)], self.prepared())
        self.assertEqual(len(marks), 2)
        self.assertEqual(marks[0], marks[1])

    def test_old_pi_generations_are_pruned_to_the_current_and_one_previous(self):
        self.reset_home()
        (self.root / "home/.local/bin").mkdir(parents=True, exist_ok=True)
        self.current_node()
        shas: list[str] = []
        runs: list[dict[str, Any]] = []
        for number in (1, 2, 3):
            self.pin_release(closure(**{"pi-devin-local/extensions/index.js": f"devin{number}\n".encode()}))
            shas.append(self.sha())
            runs.append(self.step("xsh", "pi"))
        self.assertEqual(len(set(shas)), 3)
        listed = re.compile(r"\.local/share/pi-runtime/releases/[0-9a-f]{64}")
        for run, expected in zip(runs, (shas[:1], shas[:2], shas[1:])):
            self.assertEqual(sorted(name.rsplit("/", 1)[1] for name in run["tree"] if listed.fullmatch(name)), sorted(expected))
        self.assertEqual(runs[2]["tree"][".local/share/pi-runtime/current"], ("link", f"releases/{shas[2]}"))
        self.assertNotIn(shas[0], "\n".join(runs[2]["ownership"][0]))

    def test_repinning_the_same_archive_rewrites_the_receipt_like_python(self):
        self.pin_release()
        body = self.parts["body"]
        first, second, third = self.journey([(("pi",), 0), lambda: self.pin_release(revision="9" * 40, pinned=body), (("pi",), 0),
                                             (("pi",), 0)], self.prepared())
        release = f".local/share/pi-runtime/releases/{self.sha()}"
        self.assertEqual(second["tree"][f"{release}/.usr-pi-release.json"][1], 0o600)
        self.assertNotEqual(second["tree"][f"{release}/.usr-pi-release.json"][2], first["tree"][f"{release}/.usr-pi-release.json"][2])
        self.assertEqual(second["tree"][".local/state/dl/pi"][2], digest(f"release:{'9' * 40}:{self.sha()}\n".encode()))
        self.assertEqual(third["tree"], second["tree"])

    def refuses(self, name: str, prepare: Callable[[], object], detail: str, *, status: int = 1) -> dict[str, Any]:
        with self.subTest(case=name):
            outcome = self.refusal(("pi",), prepare, detail, status=status)
            self.assertEqual(outcome["report"][-1]["state"], "failed")
            return outcome
        return {}

    def edit_pin(self, **changes: object) -> Callable[[], None]:
        def prepare() -> None:
            self.ready()
            document = json.loads(self.pin_file.read_text())
            document.update(changes)
            self.pin_file.write_text(json.dumps(document))
        return prepare

    def edit_entry(self, **changes: object) -> Callable[[], None]:
        def prepare() -> None:
            self.ready()
            document = json.loads(self.pin_file.read_text())
            document["targets"][self.key].update(changes)
            self.pin_file.write_text(json.dumps(document))
        return prepare

    def test_refused_pins_match_python(self):
        def overwritten(content: str | bytes):
            def prepare():
                self.ready()
                self.pin_file.write_bytes(content if isinstance(content, bytes) else content.encode())
            return prepare

        def missing_target():
            self.ready()
            document = json.loads(self.pin_file.read_text())
            document["targets"] = {}
            self.pin_file.write_text(json.dumps(document))

        def no_pin():
            self.ready()
            self.pin_file.unlink()

        def pin_directory():
            no_pin()
            self.pin_file.mkdir()

        def relative():
            self.ready()
            for env in (self.env, self.xsh_env):
                env["USR_PI_RUNTIME_PIN"] = "relative/pin.json"

        identity = "invalid Pi release pin: invalid identity"
        shape = "invalid Pi release pin: "
        cases = (
            ("no pin", no_pin, "cannot read Pi release pin"), ("pin directory", pin_directory, "Is a directory"),
            ("not json", overwritten("{nope"), "Expecting property name enclosed in double quotes"),
            ("empty", overwritten(""), "Expecting value: line 1 column 1 (char 0)"), ("array", overwritten("[]"), shape),
            ("relative", relative, "USR_PI_RUNTIME_PIN must be absolute"),
            ("schema", self.edit_pin(schema=2), identity), ("schema type", self.edit_pin(schema="1"), shape),
            ("bool schema", self.edit_pin(schema=True), shape), ("profile", self.edit_pin(profile="slim"), identity),
            ("version", self.edit_pin(version="1.8"), identity), ("revision", self.edit_pin(builder_revision="abc"), identity),
            ("provenance digest", self.edit_pin(provenance_sha256="A" * 64), identity),
            ("http host", self.edit_pin(release_url="http://pi.example.test/release/"), identity),
            ("query", self.edit_pin(release_url=URL + "?x=1"), identity), ("fragment", self.edit_pin(release_url=URL + "#x"), identity),
            ("userinfo", self.edit_pin(release_url="https://user@pi.example.test/release/"), identity),
            ("password", self.edit_pin(release_url="https://:secret@pi.example.test/release/"), identity),
            ("scheme", self.edit_pin(release_url="ftp://pi.example.test/release/"), identity),
            ("no host", self.edit_pin(release_url="https:///release/"), identity),
            ("brackets", self.edit_pin(release_url="https://[pi.example.test/release/"), "invalid Pi release pin: Invalid IPv6 URL"),
            ("no target", missing_target, f"invalid Pi release pin: '{self.key}'"),
            ("archive name", self.edit_entry(archive="other.tar.xz"), identity), ("archive digest", self.edit_entry(sha256="G" * 64), identity),
            ("zero bytes", self.edit_entry(bytes=0), identity), ("string bytes", self.edit_entry(bytes="9"), shape),
            ("bool bytes", self.edit_entry(bytes=True), shape),
        )
        for name, prepare, detail in cases:
            self.refuses(name, prepare, detail)

    def test_accepted_pin_locations_match_python(self):
        for name, url in (("loopback http", "http://127.0.0.1/release/"), ("localhost", "http://localhost/release/"),
                          ("ipv6 loopback", "http://[::1]/release/"), ("upper scheme", "HTTPS://pi.example.test/release/"),
                          ("empty userinfo", "https://@pi.example.test/release/"), ("no trailing slash", "https://pi.example.test/release"),
                          ("port", "https://pi.example.test:8443/release/")):
            with self.subTest(name=name):
                outcome = self.journey([(("pi",), 0)], self.prepared(url=url))[0]
                self.assertEqual(outcome["report"][-1]["state"], "applied")

    def test_node_launcher_and_pi_auth_refusals_match_python(self):
        def no_node():
            self.ready()
            shutil.rmtree(self.root / "home/.local/share/nodejs")
            for name in ("node", "npm", "npx"):
                (self.root / "home/.local/bin" / name).unlink()

        def old_node():
            self.ready()
            self._script("bin/node", "#!/bin/sh\nprintf '%s\\n' 26.11.0\n")
            shutil.rmtree(self.root / "home/.local/share/nodejs")
            for name in ("node", "npm", "npx"):
                (self.root / "home/.local/bin" / name).unlink()
            self.node_home(self.release("new"), npm="11.1.0", version="26.11.0")

        def foreign():
            self.ready()
            (self.root / "home/.local/bin/pi").write_text("#!/bin/sh\n")

        def elsewhere():
            self.ready()
            (self.root / "home/.local/bin/pi").symlink_to(self.root / "elsewhere")
            (self.root / "home/.local/state/dl").mkdir(parents=True)
            (self.root / "home/.local/state/dl/pi").write_text("x\n")

        def without_state():
            self.ready()
            (self.root / "home/.local/bin/pi").symlink_to(self.root / "home/.local/share/pi-runtime/current/bin/pi")

        for name, prepare, detail in (("foreign launcher", foreign, "already exists outside dl management"),
                                      ("foreign link", elsewhere, "already exists outside dl management"),
                                      ("link without state", without_state, "already exists outside dl management")):
            self.refuses(name, prepare, detail)
        for name, prepare, state in (("no node", no_node, "blocked"), ("old node", old_node, "blocked")):
            with self.subTest(case=name):
                outcome = self.journey([(("pi",), 1)], prepare)[0]
                self.assertEqual(outcome["report"][-1]["state"], state)
        for env in (self.env, self.xsh_env):
            env.pop("PI_CODING_AGENT_DIR")
        installed = self.journey([(("pi",), 0)], self.prepared())[0]
        self.assertIn("pi-auth", [task["name"] for task in installed["report"]])

    def test_release_acquisition_refusals_match_python(self):
        def served(url: str, body: bytes):
            def prepare():
                self.ready()
                self.offer({url: self.release_file(url.rsplit("/", 1)[1], body)})
            return prepare

        def unlisted(suffix: str):
            def prepare():
                self.ready()
                self.urls.pop(URL + suffix)
                self.serve(self.urls)
            return prepare

        def status(suffix: str, code: int):
            def prepare():
                self.ready()
                self.offer({URL + suffix: code})
            return prepare

        def archive_url() -> str:
            return URL + str(self.parts["archive"])

        def oversize_archive():
            self.ready()
            self.offer({archive_url(): self.release_file("big.tar.xz", self.parts["body"] + b"x")})

        def short_archive():
            self.ready()
            self.offer({archive_url(): self.release_file("short.tar.xz", self.parts["body"][:-1])})

        def other_archive():
            self.ready()
            self.offer({archive_url(): self.release_file("other.tar.xz", bytes([self.parts["body"][0] ^ 1]) + self.parts["body"][1:])})

        def symlinked_cache():
            self.ready()
            (self.root / "home/.cache/usr").mkdir(parents=True)
            (self.root / "home/.cache/usr/pi-releases").symlink_to(self.root)

        wrong_sha = "0" * 64
        def name() -> str:
            return f"pi-headless-usr-1.10.0-{TRIPLES[self.key]}.tar.xz"
        cases = (
            ("no provenance", unlisted("provenance.json"), "offline fixture has no https://pi.example.test/release/provenance.json"),
            ("provenance 404", status("provenance.json", 404), "cannot download the pinned Pi release from https://pi.example.test/release/ (Not Found); the existing Pi installation is unchanged"),
            ("sums 404", status("SHA256SUMS", 404), "(Not Found); the existing Pi installation is unchanged"),
            ("archive 404", lambda: (self.ready(), self.offer({archive_url(): 404})), "(Not Found); the existing Pi installation is unchanged"),
            ("no archive", lambda: (self.ready(), self.urls.pop(archive_url()), self.serve(self.urls)), "offline fixture has no"),
            ("provenance digest", self.prepared(provenance_raw=b"{}", pin={"provenance_sha256": digest(b"other")}), "Pi provenance digest mismatch"),
            ("provenance syntax", self.prepared(provenance_raw=b"{broken"), "Expecting property name enclosed in double quotes"),
            ("provenance empty", self.prepared(provenance_raw=b""), "Expecting value: line 1 column 1 (char 0)"),
            ("provenance array", self.prepared(provenance_raw=b"[]"), "AttributeError: 'list' object has no attribute 'get'"),
            ("provenance null", self.prepared(provenance_raw=b"null"), "AttributeError: 'NoneType' object has no attribute 'get'"),
            ("provenance number", self.prepared(provenance_raw=b"3"), "AttributeError: 'int' object has no attribute 'get'"),
            ("provenance string", self.prepared(provenance_raw=b'"x"'), "AttributeError: 'str' object has no attribute 'get'"),
            ("provenance bool", self.prepared(provenance_raw=b"true"), "AttributeError: 'bool' object has no attribute 'get'"),
            ("provenance too big", self.prepared(provenance_raw=b" " * (8 * 1024 * 1024 + 1)), "Pi release asset exceeds pinned size"),
            ("schema", self.prepared(provenance={"schema": 2}), "Pi provenance identity mismatch"),
            ("revision", self.prepared(provenance={"builder_revision": "1" * 40}), "Pi provenance identity mismatch"),
            ("version", self.prepared(provenance={"version": "9.9.9"}), "Pi provenance identity mismatch"),
            ("targets empty", self.prepared(provenance={"targets": {}}), "Pi provenance identity mismatch"),
            ("targets list", self.prepared(provenance={"targets": []}), "AttributeError: 'list' object has no attribute 'get'"),
            ("targets null", self.prepared(provenance={"targets": None}), "AttributeError: 'NoneType' object has no attribute 'get'"),
            ("entry digest", self.prepared(provenance_entry={"sha256": wrong_sha}), "Pi provenance identity mismatch"),
            ("entry profile", self.prepared(provenance_entry={"profile": "full"}), "Pi provenance identity mismatch"),
            ("entry extra", self.prepared(provenance_entry={"extra": True}), "Pi provenance identity mismatch"),
            ("sums disagree", lambda: (self.ready(), self.offer({URL + "SHA256SUMS": self.release_file("SHA256SUMS", f"{wrong_sha}  {name()}\n".encode())})),
             "Pi release SHA256SUMS disagrees with pin"),
            ("sums missing", served(URL + "SHA256SUMS", b"\n"), "Pi release SHA256SUMS disagrees with pin"),
            ("sums duplicated", lambda: (self.ready(), self.offer({URL + "SHA256SUMS": self.release_file("SHA256SUMS", 2 * f"{self.sha()}  {name()}\n".encode())})),
             "Pi release SHA256SUMS disagrees with pin"),
            ("sums binary marker", lambda: (self.ready(), self.offer({URL + "SHA256SUMS": self.release_file("SHA256SUMS", f"{self.sha()} *{name()}\n".encode())})),
             "Pi release SHA256SUMS disagrees with pin"),
            ("archive too big", oversize_archive, "Pi release asset exceeds pinned size"),
            ("archive short", short_archive, "Pi release archive hash or size mismatch"),
            ("archive altered", other_archive, "Pi release archive hash or size mismatch"),
            ("symlinked cache", symlinked_cache, "refusing symlinked Pi cache"),
        )
        for label, prepare, detail in cases:
            self.refuses(label, prepare, detail)

    def test_corrupt_cached_archive_is_replaced_like_python(self):
        def corrupt():
            self.ready()
            target = self.root / "home/.cache/usr/pi-releases"
            target.mkdir(parents=True)
            (target / f"{self.sha()}.tar.xz").write_bytes(b"junk")
            (target / "other.tar.xz").write_bytes(b"left alone")

        self.pin_release()
        outcome = self.journey([(("pi",), 0)], corrupt)[0]
        self.assertEqual(outcome["tree"][f".cache/usr/pi-releases/{self.sha()}.tar.xz"][0], "file")
        self.assertIn(".cache/usr/pi-releases/other.tar.xz", outcome["tree"])

    def test_archive_layout_refusals_match_python(self):
        def pinned(**options: Unpack[ReleaseOptions]) -> Callable[[], None]:
            return self.prepared(**options)

        base = closure()
        unsafe = "unsafe Pi release archive member: "
        traverse = "Pi archive traverses a link: "
        chained = "unsafe or chained Pi archive link: "
        cases = (
            ("outside node_modules", {**base, "other/file": b"x"}, unsafe + "other/file"),
            ("top level file", {**base, "stray": b"x"}, unsafe + "stray"),
            ("duplicate", {**base, "node_modules/dup": b"a", "node_modules/./dup": b"b"}, unsafe + "node_modules/dup"),
            ("hardlink", {**base, "hard:node_modules/h=node_modules/pi-subagents/index.js": b""}, unsafe + "node_modules/h"),
            ("hardlink escape", {**base, "hard:node_modules/h=../x": b""}, "unsafe archive member path: '../x'"),
            ("absolute member", {**base, "/etc/x": b"x"}, "unsafe archive member path: '/etc/x'"),
            ("dotdot member", {**base, "node_modules/../x": b"x"}, "unsafe archive member path: 'node_modules/../x'"),
            ("absolute link", {**base, "link:node_modules/l=/etc/passwd": b""}, "unsafe archive link target: '/etc/passwd'"),
            ("escaping link", {**base, "link:node_modules/l=../../x": b""}, "archive link escapes the root: '../../x'"),
            ("empty link", {**base, "link:node_modules/l=": b""}, "unsafe archive link target: ''"),
            ("dangling link", {**base, "link:node_modules/l=missing": b""}, chained + "node_modules/l"),
            ("link to directory", {**base, "link:node_modules/l=pi-subagents": b""}, chained + "node_modules/l"),
            ("chained links", {**base, "link:node_modules/a=b": b"", "link:node_modules/b=pi-subagents/index.js": b""}, chained + "node_modules/a"),
            ("below a link", {**base, "link:node_modules/l=pi-subagents/index.js": b"", "node_modules/l/x": b"x"}, traverse + "node_modules/l/x"),
            ("below a file", {**base, "node_modules/f": b"x", "node_modules/f/g": b"y"}, traverse + "node_modules/f/g"),
            ("fifo", {**base, "fifo:node_modules/q": b""}, "unsupported member type b'6' in 'node_modules/q'"),
            ("old version", {**base, "node_modules/pi-subagents/package.json": json.dumps({"version": "0.1.0"}).encode()}, "Pi release missing required runtime packages"),
            ("no manifest", {name: body for name, body in base.items() if name != "node_modules/pi-devin-local/package.json"}, "Pi release missing required runtime packages"),
            ("non-string version", {**base, "node_modules/pi-subagents/package.json": b'{"version": 87}'}, "Pi release missing required runtime packages"),
            ("manifest array", {**base, "node_modules/pi-subagents/package.json": b"[]"}, "Pi release missing required runtime packages"),
            ("manifest syntax", {**base, "node_modules/pi-subagents/package.json": b"{"}, "Pi release missing required runtime packages"),
            ("no entry point", {name: body for name, body in base.items() if name != "node_modules/pi-subagents/index.js"}, "Pi release missing required runtime packages"),
            ("no muse entry", {name: body for name, body in base.items() if name != "node_modules/pi-muse-subscription/src/index.js"}, "Pi release missing required runtime packages"),
            ("no devin entry", {name: body for name, body in base.items() if name != "node_modules/pi-devin-local/extensions/index.js"}, "Pi release missing required runtime packages"),
            ("no cli", {name: body for name, body in base.items() if not name.endswith("bundle/cli.js")}, "Pi release missing required runtime packages"),
        )
        for label, members, detail in cases:
            self.refuses(label, pinned(members=members), detail)

    def test_unreadable_archives_are_refused(self):
        junk = b"not an archive at all"
        for label, body in (("junk", junk), ("truncated tar", lzma.compress(tar_bytes(closure())[:1200]))):
            with self.subTest(case=label):
                self.reset_home()
                (self.root / "home/.local/bin").mkdir(parents=True, exist_ok=True)
                self.ready(pinned=body)
                outcome = self.step("xsh", "pi", status=1)
                self.fixture.check({"tree": outcome["tree"], "ownership": outcome["ownership"]})
                detail = json.dumps(outcome["report"])
                self.assertIn(f"install pi skipped: unsafe Pi release archive: {self.sha()}.tar.xz: not a readable tar archive: ", detail)

    def test_truncated_compression_matches_python(self):
        whole = pack(closure())
        outcomes = self.journey([(("pi",), 1)], lambda: self.ready(pinned=whole[: len(whole) // 2]))
        self.assertIn("EOFError: Compressed file ended before the end-of-stream marker was reached", json.dumps(outcomes[0]["report"]))

    def test_prefix_refusals_match_python(self):
        prefix = self.root / "home/.local/share/pi-runtime"

        def after(change: Callable[[], None]):
            def prepare():
                self.ready()
                change()
            return prepare

        def foreign_prefix():
            (prefix / "stray").mkdir(parents=True)

        def symlinked_prefix():
            prefix.symlink_to(self.root)

        def marked(**links: str) -> Path:
            (prefix / "releases").mkdir(parents=True, exist_ok=True)
            (prefix / ".usr-pi-releases").touch()
            return prefix

        def symlinked_releases():
            prefix.mkdir(parents=True)
            (prefix / "releases").symlink_to(self.root)

        def symlinked_marker():
            prefix.mkdir(parents=True)
            (prefix / ".usr-pi-releases").symlink_to(self.root / "marker")

        def foreign_selection():
            marked()
            (prefix / "current").mkdir()

        def modified_release():
            marked()
            (prefix / "releases" / self.sha()).mkdir()
            (prefix / "releases" / self.sha() / "stray").write_text("x")

        def modified_receipt():
            marked()
            (prefix / "releases" / self.sha()).mkdir()
            (prefix / "releases" / self.sha() / ".usr-pi-release.json").write_text("{")

        def release_is_a_file():
            marked()
            (prefix / "releases" / self.sha()).write_text("x")

        def prefix_is_a_file():
            prefix.write_text("x")

        cases = (
            ("foreign prefix", foreign_prefix, "refusing foreign Pi release prefix"), ("symlinked prefix", symlinked_prefix, "refusing foreign Pi release prefix"),
            ("symlinked releases", symlinked_releases, "refusing foreign symlink in Pi release prefix"),
            ("symlinked marker", symlinked_marker, "refusing foreign symlink in Pi release prefix"),
            ("foreign selection", foreign_selection, "refusing foreign Pi selection"),
            ("modified release", modified_release, "existing Pi release is modified; preserve and inspect before retry"),
            ("modified receipt", modified_receipt, "existing Pi release is modified; preserve and inspect before retry"),
            ("release is a file", release_is_a_file, "existing Pi release is modified; preserve and inspect before retry"),
            ("prefix is a file", prefix_is_a_file, "refusing foreign Pi release prefix"),
        )
        self.pin_release()
        for label, change, detail in cases:
            self.refuses(label, after(change), detail)

    def test_legacy_runtime_is_kept_and_reported_like_python(self):
        def legacy():
            self.ready()
            self.legacy_runtime()
            (self.root / "home/.local/state/dl").mkdir(parents=True)
            (self.root / "home/.local/state/dl/pi").write_text("legacy\n")
            (self.root / "home/.local/bin/pi").symlink_to(self.root / "home/.local/share/pi/bin/pi")

        outcome = self.journey([(("pi",), 0)], legacy)[0]
        self.assertIn("! Previous vendored Pi runtime kept at <root>/home/.local/share/pi; remove it once the release runtime is confirmed (sync uninstall also removes it)",
                      outcome["stderr"])
        self.assertIn("D\t<root>/home/.local/share/pi", outcome["ownership"][0])
        self.assertEqual(outcome["tree"][".local/bin/pi"], ("link", "<root>/home/.local/share/pi-runtime/current/bin/pi"))
        incomplete = self.journey([(("pi",), 0)], lambda: (self.ready(), self.legacy_runtime(stamp=False)))[0]
        self.assertEqual(incomplete["stderr"], [])
        self.assertNotIn("D\t<root>/home/.local/share/pi\n", "\n".join(incomplete["ownership"][0]) + "\n")

    def test_default_pin_location_matches_python(self):
        def default():
            self.ready()
            for env in (self.env, self.xsh_env):
                env.pop("USR_PI_RUNTIME_PIN")
            default_pin = self.root / "tools/pi/runtime.pin.json"
            default_pin.parent.mkdir(parents=True, exist_ok=True)
            default_pin.write_bytes(self.pin_file.read_bytes())

        outcome = self.journey([(("pi",), 0)], default)[0]
        self.assertEqual(outcome["report"][-1]["state"], "applied")
        def absent():
            self.ready()
            (self.root / "tools/pi/runtime.pin.json").unlink(missing_ok=True)
            for env in (self.env, self.xsh_env):
                env.pop("USR_PI_RUNTIME_PIN")

        missing = self.journey([(("pi",), 1)], absent)[0]
        self.assertIn("cannot read Pi release pin", json.dumps(missing["report"]))

    def test_download_failure_leaves_the_existing_installation_alone(self):
        self.pin_release()
        old = self.sha()

        def fail_new_release():
            self.pin_release(members={**closure(), "node_modules/extra": b"new"}, serve=False)
            self.urls.clear()
            self.serve({})

        outcomes = self.journey([(("pi",), 0), fail_new_release, (("pi",), 1)], self.prepared())
        self.assertIn("the existing Pi installation is unchanged", json.dumps(outcomes[-1]["report"]))
        self.assertEqual(outcomes[-1]["tree"][".local/bin/pi"], outcomes[0]["tree"][".local/bin/pi"])
        self.assertIn(f".local/share/pi-runtime/releases/{old}/bin/pi", outcomes[-1]["tree"])

    def desktop_bridge(self, **switches: bool) -> Callable[[], None]:
        def prepare() -> None:
            self.ready()
            for env in (self.env, self.xsh_env):
                env["DL_PROFILE"] = "desktop"
            path = self.root / "harnesses.json"
            current = json.loads(path.read_text())
            current.update({name: True for name in current})
            current.update({name.replace("_", "-"): value for name, value in switches.items()})
            path.write_text(json.dumps(current))
            settings = self.root / "dotfiles/base/.pi/agent/settings.json"
            settings.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(Path(__file__).resolve().parents[2] / "dotfiles/base/.pi/agent/settings.json", settings)
            (self.root / "home/.pi/agent").mkdir(parents=True, mode=0o755)
        return prepare

    def test_desktop_bridge_matches_python(self):
        for label, switches in (("every switch on", {"opencode_go": False}), ("bridge disabled", {"pi_subagent_bridge": False, "opencode_go": False}),
                                ("no pi", {"pi": False, "opencode_go": False})):
            with self.subTest(case=label):
                outcome = self.journey([((), 0, "bridge"), ((), 0, "bridge")], self.desktop_bridge(**switches),
                                       unordered=("stdout", "stderr", "log"))
                states = [{task["name"]: task["state"] for task in step["report"]} for step in outcome]
                expected = {"every switch on": (["applied", "applied"], ["current", "current"]),
                            "bridge disabled": (["current", "current"], ["current", "current"]),
                            "no pi": (["applied", None], ["current", None])}[label]
                for step, wanted in zip(states, expected):
                    self.assertEqual([step.get("claude-mcp"), step.get("pi-mcp")], wanted)

    def test_large_closure_matches_python(self):
        members = {**closure(), **{f"node_modules/bulk/d{index % 40}/file{index}.js": f"module {index}\n".encode() for index in range(4000)}}
        self.pin_release(members=members)
        outcome = self.journey([(("pi",), 0), (("pi",), 0)], self.prepared(members=members))[0]
        release = f".local/share/pi-runtime/releases/{self.sha()}"
        self.assertEqual(outcome["tree"][f"{release}/node_modules/bulk/d27/file3987.js"][0], "file")

    def test_tampered_generations_are_preserved_like_python(self):
        release = self.root / "home/.local/share/pi-runtime/releases"

        def tamper(change: Callable[[Path], None]):
            def step():
                change(release / self.sha())
            return step

        def edit_receipt(**changes: object):
            def change(directory: Path):
                receipt = directory / ".usr-pi-release.json"
                document = json.loads(receipt.read_text())
                for key, value in changes.items():
                    document[key] = value
                receipt.write_text(json.dumps(document))
            return change

        def edit_pin(**changes: object):
            def change(directory: Path):
                receipt = directory / ".usr-pi-release.json"
                document = json.loads(receipt.read_text())
                document["pin"].update(changes)
                receipt.write_text(json.dumps(document))
            return change

        def rewrite(name: str, body: bytes):
            return lambda directory: (directory / name).write_bytes(body)

        def chmod(name: str, mode: int):
            return lambda directory: (directory / name).chmod(mode)

        def replace_with_link(name: str):
            def change(directory: Path):
                (directory / name).unlink()
                (directory / name).symlink_to("elsewhere")
            return change

        def add_link(directory: Path):
            (directory / "extra-link").symlink_to("pi")

        def retarget_current(directory: Path):
            (directory.parent.parent / "current").unlink()
            (directory.parent.parent / "current").symlink_to(f"releases/{'0' * 64}")

        def hide_receipt(directory: Path):
            (directory / ".usr-pi-release.json").unlink()

        self.pin_release()
        changes = (
            ("content", rewrite("bin/pi", b"#!/bin/sh\n")), ("mode", chmod("bin/pi", 0o700)),
            ("link", replace_with_link("node_modules/pi-subagents/index.js")), ("extra link", add_link),
            ("target", edit_receipt(target=next(key for key in TRIPLES if key != self.key))), ("profile", edit_pin(profile="full")),
            ("version", edit_pin(version="1.8.1")), ("files", edit_receipt(files={})), ("no files", edit_receipt(files=None)),
            ("pin shape", edit_receipt(pin={})), ("no receipt", hide_receipt),
        )
        for label, change in changes:
            with self.subTest(case=label):
                outcome = self.journey([(("pi",), 0), tamper(change), (("pi",), 1)], self.prepared())[-1]
                self.assertIn("existing Pi release is modified; preserve and inspect before retry", json.dumps(outcome["report"]))
        with self.subTest(case="selection moved"):
            outcome = self.journey([(("pi",), 0), tamper(retarget_current), (("pi",), 0)], self.prepared())[-1]
            self.assertEqual(outcome["tree"][".local/share/pi-runtime/current"], ("link", f"releases/{self.sha()}"))

    def test_unchanged_checks_follow_the_receipt_state_and_launcher(self):
        def unlink(name: str):
            return lambda: (self.root / "home/.local" / name).unlink()

        def state(text: str):
            return lambda: (self.root / "home/.local/state/dl/pi").write_text(text)

        def point_launcher_at_legacy():
            (self.root / "home/.local/bin/pi").unlink()
            (self.root / "home/.local/bin/pi").symlink_to(self.root / "home/.local/share/pi/bin/pi")

        for label, change in (("other state", state("other\n")), ("legacy launcher", point_launcher_at_legacy),
                              ("no launcher", unlink("bin/pi"))):
            with self.subTest(case=label):
                before, after = self.journey([(("pi",), 0), change, (("pi",), 0)], self.prepared())
                self.assertEqual(after["tree"][".local/bin/pi"], before["tree"][".local/bin/pi"])
                self.assertEqual(after["tree"][".local/state/dl/pi"][2], before["tree"][".local/state/dl/pi"][2])
        with self.subTest(case="no state"):
            outcome = self.journey([(("pi",), 0), unlink("state/dl/pi"), (("pi",), 1)], self.prepared())[-1]
            self.assertIn("already exists outside dl management", json.dumps(outcome["report"]))

for _name in dir(node_tests.XshNodeToolsTests):
    if _name.startswith("test") and _name not in vars(XshPiToolsTests):
        setattr(XshPiToolsTests, _name, None)


if __name__ == "__main__":
    unittest.main()
