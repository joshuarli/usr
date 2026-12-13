"""`sync tools` for archive-bundle tools through the XSH executor over served GitHub releases and fake commands, replayed against fixtures recorded from the Python executor."""

from __future__ import annotations

import gzip
import hashlib
import io
import json
import plistlib
import re
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import unittest
import zipfile
from collections.abc import Mapping
from unittest import mock
from pathlib import Path
from typing import Any, Literal

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import test_xsh_tools_release as release  # noqa: E402
import xsh_prepared  # noqa: E402
from test_xsh_uninstall import corruptions  # noqa: E402

SHA = "a" * 40
OTHER = "b" * 40
SSH_COMMANDS = ["ssh", "ssh-keygen", "ssh-agent", "ssh-add", "sftp", "scp"]
OXISH_COMMANDS = ["oxish-server", "oxish-session"]
BUILD = "laputa-systems/ssh-build"
FFMPEG = "laputa-systems/ffmpeg-build"
R1, R2, R3 = (f"release-{digit * 40}" for digit in "123")
MAJORS = {"libavcodec": 63, "libavdevice": 63, "libavfilter": 12, "libavformat": 63, "libavutil": 61,
          "libswresample": 7, "libswscale": 10}
TRIPLES = {"linux": "x86_64-unknown-linux-musl", "darwin": "aarch64-apple-darwin"}
type ArchiveMember = bytes | tuple[bytes | None, int] | None
type RuntimeMember = (tuple[str, Literal["file", "raw"], bytes] | tuple[str, Literal["link", "hardlink"], str]
                      | tuple[str, Literal["fifo"], None])


def elf_library(soname: str) -> bytes:
    strtab = b"\0" + soname.encode() + b"\0"
    dynamic_offset = 64 + 2 * 56
    strtab_offset = dynamic_offset + 64
    total = strtab_offset + len(strtab)
    header = b"\x7fELF" + bytes([2, 1, 1, 0]) + bytes(8)
    header += struct.pack("<HHIQQQIHHHHHH", 3, 0xB7, 1, 0, 64, 0, 0, 64, 56, 2, 0, 0, 0)
    load = struct.pack("<IIQQQQQQ", 1, 5, 0, 0, 0, total, total, 0x1000)
    dyn = struct.pack("<IIQQQQQQ", 2, 6, dynamic_offset, dynamic_offset, dynamic_offset, 64, 64, 8)
    entries = struct.pack("<qQqQqQqQ", 5, strtab_offset, 10, len(strtab), 14, 1, 0, 0)
    return header + load + dyn + entries + strtab


def macho_library(install_name: str) -> bytes:
    name = install_name.encode() + b"\0"
    name += bytes(-len(name) % 8)
    command = struct.pack("<IIIIII", 0xD, 24 + len(name), 24, 0, 0, 0) + name
    return struct.pack("<IIIIIIII", 0xFEEDFACF, 0x0100000C, 0, 6, 1, len(command), 0, 0) + command


class RuntimeSpec:
    def __init__(self, os_name: str, tag: str, upstream: str):
        self.os_name, self.tag, self.upstream = os_name, tag, upstream
        self.triple = TRIPLES[os_name]
        self.build_tag = tag.startswith("release-")
        if self.build_tag:
            self.top = f"ffmpeg-runtime-{upstream}-{self.triple}"
            self.asset = self.top + ".tar.xz"
        else:
            self.top = f"ffmpeg-{upstream}+{tag}-{self.triple}-runtime"
            self.asset = self.top + ".tar.gz"
        self.manifest_overrides: dict[str, object] = {}
        self.release_manifest = {"schema_version": 1, "product": "ffmpeg-runtime", "version": upstream,
                                 "target": self.triple, "source_revision": tag.removeprefix("release-")}
        self.programs = {name: f"#!/bin/sh\nprintf '{name} %s\\n' \"$*\" >> \"$HOME/../commands.log\"\nexit 0\n".encode()
                         for name in ("ffmpeg", "ffprobe")}
        self.identity: dict[str, str] = {}
        self.manifest_sha: dict[str, str] = {}
        self.omit: set[str] = set()
        self.extra: list[RuntimeMember] = []
        self.bundled: tuple[str, ...] = ()
        self.corrupt_after_manifest: set[str] = set()

    def library_files(self, name: str) -> tuple[str, list[str], str]:
        major = MAJORS[name]
        if self.os_name == "darwin":
            return (f"lib/{name}.{major}.1.102.dylib",
                    [f"lib/{name}.{major}.dylib", f"lib/{name}.dylib"], f"@rpath/{name}.{major}.dylib")
        return (f"lib/{name}.so.{major}.1.102",
                [f"lib/{name}.so.{major}", f"lib/{name}.so"], f"{name}.so.{major}")

    def build(self) -> bytes:
        key = "install_name" if self.os_name == "darwin" else "soname"
        entries: list[RuntimeMember] = []
        libraries: dict[str, dict[str, str | list[str]]] = {}
        for name in MAJORS:
            file, links, expected = self.library_files(name)
            identity = self.identity.get(name, expected)
            data = macho_library(identity) if self.os_name == "darwin" else elf_library(identity)
            libraries[name] = {"file": file, "links": links, key: expected,
                               "sha256": self.manifest_sha.get(name, hashlib.sha256(data).hexdigest())}
            if name in self.omit:
                continue
            entries.append((file, "file", data + (b"x" if name in self.corrupt_after_manifest else b"")))
            entries += [(link, "link", Path(file).name) for link in links]
        for name in self.bundled:
            file = f"lib/{name}.so.2"
            data = elf_library(f"{name}.so.2")
            libraries[name] = {"file": file, "links": [], key: f"{name}.so.2", "sha256": digest(data)}
            entries.append((file, "file", data))
        manifest: dict[str, object] = {
            "libraries": libraries, "profile": "runtime", "target": self.triple,
            "sources": {"ffmpeg": {"version": self.upstream}},
            "producer": {"commit": self.tag.removeprefix("release-"), "repository": FFMPEG},
            "release": {"archive": self.asset},
        }
        manifest.update(self.manifest_overrides)
        entries.append(("share/ffmpeg-build/manifest.json", "file", json.dumps(manifest).encode()))
        entries += [(f"bin/{name}", "file", data) for name, data in self.programs.items()]
        entries += self.extra
        return runtime_archive(self.top, entries, self.build_tag)

    def manifest_name(self) -> str:
        return f"ffmpeg-runtime-{self.upstream}-{self.triple}.manifest.json"


def runtime_archive(top: str, entries: list[RuntimeMember], compress_xz: bool) -> bytes:
    buffer = io.BytesIO()
    archive = tarfile.open(fileobj=buffer, mode="w:xz") if compress_xz else tarfile.open(fileobj=buffer, mode="w")
    with archive as tar:
        root = tarfile.TarInfo(top)
        root.type = tarfile.DIRTYPE
        root.mode = 0o755
        tar.addfile(root)
        for name, kind, payload in entries:
            full = name if name.startswith(("/", "..")) or kind == "raw" else f"{top}/{name}"
            info = tarfile.TarInfo(full)
            info.mode = 0o755
            if kind in ("file", "raw"):
                assert isinstance(payload, bytes)
                info.size = len(payload)
                tar.addfile(info, io.BytesIO(payload))
            elif kind in ("link", "hardlink"):
                assert isinstance(payload, str)
                info.type = tarfile.SYMTYPE if kind == "link" else tarfile.LNKTYPE
                info.linkname = payload
                tar.addfile(info)
            elif kind == "fifo":
                info.type = tarfile.FIFOTYPE
                tar.addfile(info)
    return buffer.getvalue() if compress_xz else gzip.compress(buffer.getvalue(), mtime=0)


def digest(body: bytes) -> str:
    return hashlib.sha256(body).hexdigest()


def gzipped(members: dict[str, bytes]) -> bytes:
    """A tar.gz of regular files that is the same bytes on every call."""
    buffer = io.BytesIO()
    with gzip.GzipFile(fileobj=buffer, mode="wb", mtime=0) as compressed, tarfile.open(fileobj=compressed, mode="w") as bundle:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size, info.mode = len(data), 0o644
            bundle.addfile(info, io.BytesIO(data))
    return buffer.getvalue()


def archived(members: Mapping[str, ArchiveMember], extension: str = "tar.xz") -> bytes:
    """A tar.xz or zip whose values are file bytes (mode 755), `(bytes, mode)`, or `None` for a directory.

    A `fifo:` name makes a FIFO, `link:NAME=TARGET` a symlink and `hard:NAME=TARGET` a hard link.
    """
    buffer = io.BytesIO()
    if extension == "zip":
        with zipfile.ZipFile(buffer, "w") as bundle:
            for name, value in members.items():
                if name.startswith("link:"):
                    link, target = name[5:].split("=", 1)
                    info = zipfile.ZipInfo(link)
                    info.create_system, info.external_attr = 3, 0o120777 << 16
                    bundle.writestr(info, target)
                    continue
                data, mode = value if isinstance(value, tuple) else (value, 0o755)
                info = zipfile.ZipInfo(name + "/" if data is None else name)
                info.create_system, info.external_attr = 3, ((0o40000 if data is None else 0o100000) | mode) << 16
                bundle.writestr(info, data or b"")
        return buffer.getvalue()
    with tarfile.open(fileobj=buffer, mode="w:xz") as bundle:
        for name, value in members.items():
            data, mode = value if isinstance(value, tuple) else (value, 0o755)
            info = tarfile.TarInfo(name)
            info.mode = mode
            if name.startswith("fifo:"):
                info.name, info.type = name[5:], tarfile.FIFOTYPE
            elif name.startswith("link:") or name.startswith("hard:"):
                info.name, info.linkname = name[5:].split("=", 1)
                info.type = tarfile.SYMTYPE if name.startswith("link:") else tarfile.LNKTYPE
            elif data is None:
                info.name, info.type, info.mode = name, tarfile.DIRTYPE, mode if value is not None else 0o755
            else:
                info.size = len(data)
            bundle.addfile(info, io.BytesIO(data) if data is not None and info.size else None)
    return buffer.getvalue()


class XshArchiveToolsTests(release.XshReleaseToolsTests):
    """`sync tools` for archive-bundle tools over a served fixture, checked against the recorded fixtures in `tools/sync/fixtures/test_xsh_tools_archive`."""

    def replays(self) -> bool:
        return type(self) is XshArchiveToolsTests or super().replays()

    def normalize(self, text: str) -> str:
        text = re.sub(r"(/releases/\.)(?:(?:ssh|oxish|bctl|ffmpeg)\.\w+(?:\.tmp)?|tmp\w+)", r"\1<stage>", text)
        text = re.sub(r"(/\.local/bin/)\.([\w-]+)\.\w{6,}(?:\.tmp)?", r"\1.\2.<stage>", text)
        text = re.sub(r"(/Applications/\.)(?:player\.\w+|tmp\w+)", r"\1<stage>", text)
        text = re.sub(r"(/releases/\.)(?:player\.\w+|tmp\w+)", r"\1<stage>", text)
        text = re.sub(r"(\.tar\.xz: )tmp\w+(: )", r"\1<archive>\2", text)
        return re.sub(r"-D \S+", "-D <tmp>", text)

    def snapshot(self) -> dict[str, tuple[Any, ...]]:
        found = super().snapshot()
        home = self.root / "home"
        for path in sorted(home.rglob("*")):
            if path.parent == home / ".local/state/dl" and path.is_file():
                found[self.normalize(str(path.relative_to(home)))] = ("record", path.read_text())
            if path.is_dir() and not path.is_symlink():
                found[self.normalize(str(path.relative_to(home)))] = ("dir", stat.S_IMODE(path.stat().st_mode))
        return found

    def trace(self, executor: str, tools: list[str], steps) -> list[dict[str, Any]]:
        for flag in ("rpath-fail", "sign-fail"):
            (self.root / flag).unlink(missing_ok=True)
        return super().trace(executor, tools, steps)

    def build(self, product: str = "ssh", *, tag: str = f"release-{SHA}", version: str = "1.2.3", etag: str = '"one"',
              members: Mapping[str, ArchiveMember] | None = None, extension: str = "tar.xz", listed: bool = True, sums_digest: str = "",
              manifest: dict[str, Any] | bytes | Literal[False] | None = None, feed: bool = True, tags: list[tuple[str, str]] | None = None,
              body: bytes | None = None, extra_sums: dict[str, str] | None = None, **extra: object) -> str:
        """Serve a release of the ssh-build repository with its archive, manifest and SHA256SUMS; returns the archive name."""
        if feed:
            self.feed(BUILD, tags or [(tag, "2026-01-02T00:00:00Z")])
        asset = f"{product}-{version}-{self.triple}.{extension}"
        stem = f"{product}-{version}-{self.triple}"
        commands = SSH_COMMANDS if product == "ssh" else OXISH_COMMANDS
        prefix = "" if product == "ssh" else "bin/"
        content = {prefix + name: release.program(name, version) for name in commands} if members is None else members
        packed = body if body is not None else archived(content, extension)
        base = f"https://github.com/{BUILD}/releases/download/{tag}"
        self.put(f"{base}/{asset}", packed, etag=etag, **extra)
        described = {"schema_version": 1, "product": product, "version": version, "target": self.triple, "source_revision": tag[8:]}
        if isinstance(manifest, dict):
            described.update(manifest)
        manifest_body = manifest if isinstance(manifest, bytes) else json.dumps(described).encode()
        lines = {}
        if listed:
            lines[asset] = sums_digest or digest(packed)
        if manifest is not False:
            self.put(f"{base}/{stem}.manifest.json", manifest_body)
            lines[f"{stem}.manifest.json"] = digest(manifest_body)
        lines.update(extra_sums or {})
        self.merge_sums(base, lines)
        return asset

    def merge_sums(self, base: str, lines: dict[str, str]):
        """Add lines to the served SHA256SUMS of a release, keeping what it already lists."""
        served = self.fixtures.get(f"{base}/SHA256SUMS")
        known: dict[str, str] = {}
        if served:
            for line in Path(served["path"]).read_text().splitlines():
                checksum, name = line.split("  ", 1)
                known[name] = checksum
        self.sums(base, known | lines)

    def test_ssh_installs_repeats_and_replaces_like_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.ssh_installs_repeats_and_replaces_like_python_on(platform)

    def ssh_installs_repeats_and_replaces_like_python_on(self, platform: str):
        self.use(platform)
        data = ".local/share"
        second = f"release-{OTHER}"

        def fresh():
            self.build()

        def repeat():
            pass

        def newer():
            self.build(tag=second, version="1.3.0", etag='"two"', tags=[(second, "2026-02-01T00:00:00Z"), (f"release-{SHA}", "2026-01-02T00:00:00Z")])

        def retagged():
            self.build(tag=second, version="1.3.0", etag='"three"', tags=[(second, "2026-02-01T00:00:00Z")])

        def repaired():
            (self.root / "home/.local/bin/scp").unlink()

        steps = self.compare(["ssh"], [(fresh, 0), (repeat, 0), (newer, 0), (retagged, 0), (repaired, 0)])
        self.assertEqual(self.states(steps[0]), ["applied"], platform)
        home = steps[0]["home"]
        release_dir = f"{self.root}/home/{data}/ssh/releases/release-{SHA}-{self.triple}"
        self.assertEqual(home[f"{data}/ssh/current"], ("link", release_dir))
        self.assertEqual(home[".local/bin/ssh"], ("link", f"{self.root}/home/{data}/ssh/current/ssh"))
        self.assertEqual(home[f"{data}/ssh/releases/release-{SHA}-{self.triple}"], ("dir", self.made(0o700)))
        self.assertEqual(home[f"{data}/ssh/releases/release-{SHA}-{self.triple}/ssh"], ("file", 0o755, digest(release.program("ssh", "1.2.3"))))
        self.assertEqual(home[".local/state/dl/ssh"], ("record", '"one"\n'))
        self.assertIn(f"✓ Installed {self.root}/home/.local/bin/ssh", steps[0]["stdout"])
        self.assertIn(f"↓ Downloading ssh-1.2.3-{self.triple}.tar.xz ...", steps[0]["stdout"])
        self.assertEqual(steps[1]["home"], home)
        self.assertIn(f"· ssh is current (release-{SHA})", steps[1]["stdout"])
        self.assertEqual([line for line in steps[1]["stdout"] if line.startswith(("✓", "↓"))], [])
        self.assertEqual(steps[2]["home"][f"{data}/ssh/current"], ("link", f"{self.root}/home/{data}/ssh/releases/{second}-{self.triple}"))
        self.assertIn(f"{data}/ssh/releases/release-{SHA}-{self.triple}", steps[2]["home"])
        self.assertEqual(steps[3]["home"][".local/state/dl/ssh"], ("record", '"three"\n'))
        self.assertEqual(steps[4]["home"][".local/bin/scp"], steps[3]["home"][".local/bin/scp"])

    def test_oxish_installs_and_reports_the_missing_launcher_like_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.use(platform)
                steps = self.compare(["oxish"], [(lambda: self.build("oxish"), 1), (lambda: None, 1)])
                self.assertEqual(self.states(steps[0]), ["failed"], platform)
                self.assertEqual(self.details(steps[0]), ["missing oxish"], platform)
                home = steps[0]["home"]
                root = f"{self.root}/home/.local/share/oxish"
                self.assertEqual(home[".local/bin/oxish-server"], ("link", f"{root}/current/bin/oxish-server"))
                self.assertEqual(home[".local/bin/oxish-session"], ("link", f"{root}/current/bin/oxish-session"))
                self.assertEqual(home[".local/state/dl/oxish-server"], ("record", '"one"\n'))
                self.assertIn(f"✓ Installed {self.root}/home/.local/bin/oxish-server", steps[0]["stdout"])
                self.assertIn(f"· oxish is current (release-{SHA})", steps[1]["stdout"])

    def pin_build(self, tool: str, tag: str, asset: str, sha256: str, repository: str = BUILD):
        pin = self.root / "build.pin.json"
        document: dict[str, Any] = json.loads(pin.read_text()) if pin.exists() else {"schema": 1, "tools": {}}
        document["tools"][tool] = {"repository": repository, "tag": tag, "assets": {self.triple: {"name": asset, "sha256": sha256}}}
        pin.write_text(json.dumps(document))

    def served_digest(self, tag: str, asset: str, repository: str = BUILD) -> str:
        return digest(Path(self.fixtures[f"https://github.com/{repository}/releases/download/{tag}/{asset}"]["path"]).read_bytes())

    def test_a_pinned_ffmpeg_release_is_installed_and_a_newer_release_is_ignored(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.use(platform)
                tags = [(R2, "2026-02-01T00:00:00Z"), (R1, "2026-01-02T00:00:00Z")]

                def pin_held(tags=tags):
                    spec = self.ffmpeg_release(R1, tags=tags)
                    self.ffmpeg_release(R2, feed=False, etag='"two"')
                    self.pin_build("ffmpeg", R1, spec.asset, self.served_digest(R1, spec.asset, FFMPEG), FFMPEG)

                def pin_newer(platform=platform):
                    spec = RuntimeSpec(platform, R2, "9.0.2")
                    self.pin_build("ffmpeg", R2, spec.asset, self.served_digest(R2, spec.asset, FFMPEG), FFMPEG)

                steps = self.trace("xsh", ["ffmpeg"], [(pin_held, 0), (lambda: None, 0), (pin_newer, 0)])
                self.assertEqual(self.states(steps[0]), ["applied"])
                self.assertEqual(steps[0]["home"][".local/share/ffmpeg/current"][0], "link")
                self.assertIn(f"{R1}-{self.triple}-runtime", steps[0]["home"][".local/share/ffmpeg/current"][1])
                self.assertNotIn(f".local/share/ffmpeg/releases/{R2}-{self.triple}-runtime", steps[0]["home"])
                self.assertEqual(self.states(steps[1]), ["current"])
                self.assertIn(f"{R2}-{self.triple}-runtime", steps[2]["home"][".local/share/ffmpeg/current"][1])
                self.assertNotIn(f".local/share/ffmpeg/releases/{R1}-{self.triple}-runtime", steps[2]["home"])

    def test_a_pinned_build_release_is_installed_and_a_newer_release_is_ignored(self):
        for platform in ("darwin", "linux"):
            for product in ("ssh", "oxish"):
                with self.subTest(platform=platform, product=product):
                    self.pinned_build_release_is_installed_and_a_newer_release_is_ignored(platform, product)

    def pinned_build_release_is_installed_and_a_newer_release_is_ignored(self, platform: str, product: str):
        self.use(platform)
        held, newer = f"release-{SHA}", f"release-{OTHER}"
        tags = [(newer, "2026-02-01T00:00:00Z"), (held, "2026-01-02T00:00:00Z")]
        home = f"{self.root}/home/.local/share/{product}"
        record = ".local/state/dl/" + ("ssh" if product == "ssh" else "oxish-server")

        def serve():
            self.build(product, tag=held, version="1.2.3", tags=tags)
            self.build(product, tag=newer, version="1.3.0", etag='"two"', feed=False)

        def pin_held():
            serve()
            asset = f"{product}-1.2.3-{self.triple}.tar.xz"
            self.pin_build(product, held, asset, self.served_digest(held, asset))

        def pin_newer():
            asset = f"{product}-1.3.0-{self.triple}.tar.xz"
            self.pin_build(product, newer, asset, self.served_digest(newer, asset))

        steps = self.trace("xsh", [product], [(pin_held, 1 if product == "oxish" else 0), (lambda: None, 1 if product == "oxish" else 0),
                                             (pin_newer, 1 if product == "oxish" else 0)])
        self.assertEqual(steps[0]["home"][f".local/share/{product}/current"], ("link", f"{home}/releases/{held}-{self.triple}"))
        self.assertNotIn(f".local/share/{product}/releases/{newer}-{self.triple}", steps[0]["home"])
        self.assertEqual(steps[0]["home"][record], ("record", '"one"\n'))
        self.assertNotIn("1.3.0", "".join(steps[0]["stdout"]))
        self.assertEqual(steps[1]["home"], steps[0]["home"])
        self.assertIn(f"{product} is current ({held})", "\n".join(steps[1]["stdout"]))
        self.assertEqual(steps[2]["home"][f".local/share/{product}/current"], ("link", f"{home}/releases/{newer}-{self.triple}"))
        self.assertEqual(steps[2]["home"][record], ("record", '"two"\n'))

    def test_old_build_releases_are_pruned_to_the_current_and_one_previous(self):
        for platform in ("darwin", "linux"):
            for product in ("ssh", "oxish"):
                with self.subTest(platform=platform, product=product):
                    self.use(platform)
                    tags = [R1, R2, R3]

                    def install(index: int, product: str = product, tags: list[str] = tags):
                        def prepare():
                            self.build(product, tag=tags[index], version=f"1.{index}.0", etag=f'"{index}"',
                                       tags=[(tags[at], f"2026-01-0{at + 1}T00:00:00Z") for at in range(index, -1, -1)])
                        return prepare

                    status = 1 if product == "oxish" else 0
                    steps = self.trace("xsh", [product], [(install(0), status), (install(1), status), (install(2), status)])
                    releases = re.compile(rf"\.local/share/{product}/releases/[^/]+")
                    for step, expected in zip(steps, ([R1], [R1, R2], [R2, R3])):
                        found = sorted(name.rsplit("/", 1)[1] for name in step["home"] if releases.fullmatch(name))
                        self.assertEqual(found, sorted(f"{tag}-{self.triple}" for tag in expected))
                    self.assertEqual(steps[2]["home"][f".local/share/{product}/current"],
                                     ("link", f"{self.root}/home/.local/share/{product}/releases/{R3}-{self.triple}"))

    def test_a_pinned_build_release_that_differs_from_its_pin_is_refused(self):
        self.use("linux")
        held = f"release-{SHA}"
        asset = f"ssh-1.2.3-{self.triple}.tar.xz"

        def serve(pinned: str, name: str = asset, document: str | None = None):
            def prepare():
                (self.root / "build.pin.json").unlink(missing_ok=True)
                self.build(tag=held, version="1.2.3")
                self.pin_build("ssh", held, name, pinned or self.served_digest(held, asset))
                if document is not None:
                    (self.root / "build.pin.json").write_text(document)
            return prepare

        refusals = {
            "wrong digest": (serve("0" * 64), f"pinned ssh release {held} lists {asset} with sha256"),
            "wrong asset": (serve("", f"ssh-9.9.9-{self.triple}.tar.xz"), f"pinned ssh release {held} lists {asset} with sha256"),
            "not json": (serve("", document="{"), "build.pin.json is not valid"),
            "wrong shape": (serve("", document='{"schema": 1, "tools": {"ssh": []}}'), "build.pin.json is not valid"),
            "unknown schema": (serve("", document='{"schema": 2, "tools": {}}'), "build.pin.json is not valid"),
        }
        for name, (prepare, fragment) in refusals.items():
            with self.subTest(refusal=name):
                step = self.trace("xsh", ["ssh"], [(prepare, 1)])[0]
                self.expect_failure(step, fragment)
                self.assertNotIn(".local/bin/ssh", step["home"], name)
                self.assertNotIn(".local/state/dl/ssh", step["home"], name)

    def test_a_pinned_build_release_that_is_not_served_keeps_the_installed_release(self):
        self.use("linux")
        held = f"release-{SHA}"
        asset = f"ssh-1.2.3-{self.triple}.tar.xz"

        def installed():
            self.build(tag=held, version="1.2.3")
            self.pin_build("ssh", held, asset, self.served_digest(held, asset))

        def unserved():
            self.unserve(f"https://github.com/{BUILD}/releases/download/{held}/SHA256SUMS")

        steps = self.trace("xsh", ["ssh"], [(installed, 0), (unserved, 0)])
        self.assertIn("keeping installed ssh (no release found; will retry next run)", "\n".join(steps[1]["stderr"]))
        self.assertEqual(steps[1]["home"], steps[0]["home"])

    def test_bundle_refusals_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.bundle_refusals_match_python_on(platform)

    def bundle_refusals_match_python_on(self, platform: str):
        self.use(platform)
        asset = f"ssh-1.2.3-{self.triple}.tar.xz"
        junk = {"ssh": release.program("ssh", "x")}
        refusals: dict[str, tuple[Any, str]] = {
            "no feed": (lambda: self.build(feed=False), "no release found"),
            "ambiguous": (lambda: self.build(extra_sums={f"ssh-1.2.4-{self.triple}.zip": "0" * 64}), "no release found"),
            "manifest missing": (lambda: self.build(manifest=False), f"release-{SHA} ssh-1.2.3-{self.triple}.manifest.json is missing or does not match SHA256SUMS"),
            "manifest not json": (lambda: self.build(manifest=b"{"), "is missing or does not match SHA256SUMS"),
            "manifest not an object": (lambda: self.build(manifest=b"[1]"), "is missing or does not match SHA256SUMS"),
            "manifest version": (lambda: self.build(manifest={"version": "9"}), f"does not describe {asset}"),
            "manifest target": (lambda: self.build(manifest={"target": "x"}), f"does not describe {asset}"),
            "manifest product": (lambda: self.build(manifest={"product": "oxish"}), f"does not describe {asset}"),
            "manifest revision": (lambda: self.build(manifest={"source_revision": OTHER}), f"does not describe {asset}"),
            "manifest schema": (lambda: self.build(manifest={"schema_version": 2}), f"does not describe {asset}"),
            "download": (lambda: self.build(status_unranged=500), f"{asset} download failed"),
            "unlisted": (lambda: self.build(listed=False, extra_sums={"other": "0" * 64}), "no release found"),
            "digest": (lambda: self.build(sums_digest="1" * 64), f"{asset} checksum mismatch"),
            "escape": (lambda: self.build(members={**junk, "../evil": b"x"}), f"{asset} contains an invalid path"),
            "absolute": (lambda: self.build(members={**junk, "/evil": b"x"}), f"{asset} contains an invalid path"),
            "garbage": (lambda: self.build(body=b"not an archive"), f"{asset} contains an invalid path"),
            "special": (lambda: self.build(members={**junk, "fifo:pipe": b""}), f"{asset} could not be extracted"),
            "link escape": (lambda: self.build(members={**junk, "link:bad=../../x": b""}), f"{asset} could not be extracted"),
            "incomplete": (lambda: self.build(members={"ssh": release.program("ssh", "x")}), f"{asset} is missing the ssh bundle"),
            "not executable": (lambda: self.build(members={name: release.program(name, "x") for name in SSH_COMMANDS} | {"scp": (b"x", 0o644)}),
                               f"{asset} is missing the ssh bundle"),
        }
        for name, (prepare, fragment) in refusals.items():
            with self.subTest(refusal=name):
                refused = self.compare(["ssh"], [(prepare, 1)])
                self.expect_failure(refused[0], fragment)
                self.assertNotIn(".local/bin/ssh", refused[0]["home"], name)
                self.assertNotIn(".local/state/dl/ssh", refused[0]["home"], name)
        def served():
            self.build()

        feed = f"https://github.com/{BUILD}/releases.atom"
        kept = self.compare(["ssh"], [(served, 0), (lambda: self.unserve(feed), 0)])
        self.assertIn("! Warning: keeping installed ssh (no release found; will retry next run)", "\n".join(kept[1]["stderr"]))
        self.assertEqual(kept[1]["home"], kept[0]["home"])
        failed = self.compare(["ssh"], [(served, 0), (lambda: self.build(etag='"two"', status_unranged=500), 1)])
        self.expect_failure(failed[1], f"{asset} download failed")
        self.assertEqual(failed[1]["home"], failed[0]["home"])


    def test_bundle_layout_conflicts_match_python(self):
        self.use("linux")
        home = self.root / "home"
        ssh = home / ".local/share/ssh"
        bin_dir = home / ".local/bin"
        release_dir = ssh / "releases" / f"release-{SHA}-{self.triple}"
        elsewhere = self.root / "elsewhere"
        elsewhere.mkdir()

        def seed(prepare):
            def seeded():
                self.build()
                bin_dir.mkdir(parents=True, exist_ok=True)
                prepare()
            return seeded

        def old_release():
            (ssh / "releases/old").mkdir(parents=True)
            (ssh / "releases/old/ssh").write_text("old")
            (ssh / "current").symlink_to(ssh / "releases/old")
            (bin_dir / "ssh").symlink_to(ssh / "releases/old/ssh")
            (bin_dir / "scp").symlink_to(ssh / "current/scp")
            (bin_dir / "sftp").symlink_to(ssh / "current/sftp")

        def beyond_current():
            old_release()
            (ssh / "releases/old").rename(ssh / "releases/gone")

        def file_at(path: Path, text: str = "x"):
            def made():
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)
            return made

        def link_at(path: Path, target: Path):
            def made():
                path.parent.mkdir(parents=True, exist_ok=True)
                path.symlink_to(target)
            return made

        def directory_at(path: Path):
            return lambda: path.mkdir(parents=True)

        unmanaged = "is not a dl-managed symlink"
        refused = {
            "launcher file": (file_at(bin_dir / "ssh"), unmanaged),
            "launcher elsewhere": (link_at(bin_dir / "ssh-add", elsewhere), unmanaged),
            "launcher into a foreign release": (link_at(bin_dir / "scp", ssh / "releases/x/y/scp"), unmanaged),
            "launcher through a missing current": (link_at(bin_dir / "scp", ssh / "current/scp"), unmanaged),
            "launcher through a vanished release": (beyond_current, unmanaged),
            "stale link through a missing current": (link_at(bin_dir / "ssh", ssh / "current/ssh"), unmanaged),
            "launcher through an unmanaged command": (link_at(bin_dir / "scp", ssh / "releases/x/other"), unmanaged),
            "launcher into a dot release": (link_at(bin_dir / "scp", ssh / "releases/../scp"), unmanaged),
            "releases file": (file_at(ssh / "releases"), f"{ssh}/releases is not a directory"),
            "releases link": (link_at(ssh / "releases", elsewhere), f"{ssh}/releases is not a directory"),
            "current directory": (directory_at(ssh / "current"), f"{ssh}/current is not a dl-managed symlink"),
            "current file": (file_at(ssh / "current"), f"{ssh}/current is not a dl-managed symlink"),
            "release differs": (file_at(release_dir / "ssh", "other"), f"{release_dir} already exists"),
            "release is a file": (file_at(release_dir), f"{release_dir} already exists"),
            "release is a link": (link_at(release_dir, elsewhere), f"{release_dir} already exists"),
        }
        for name, (prepare, fragment) in refused.items():
            with self.subTest(refusal=name):
                result = self.compare(["ssh"], [(seed(prepare), 1)])
                self.expect_failure(result[0], fragment)
        accepted = {
            "managed old release": old_release,
            "dangling current": link_at(ssh / "current", ssh / "releases/vanished"),
            "unrelated state": file_at(home / ".local/state/dl/ssh", "stale"),
            "release dir exists and is empty of conflicts": lambda: None,
        }
        for name, prepare in accepted.items():
            with self.subTest(accepted=name):
                result = self.compare(["ssh"], [(seed(prepare), 0)])
                self.assertEqual(self.states(result[0]), ["applied"], name)
        def reinstall():
            for name in (*SSH_COMMANDS, "../share/ssh/current", "../state/dl/ssh"):
                (bin_dir / name).unlink()

        same_release = self.compare(["ssh"], [(lambda: self.build(), 0), (reinstall, 0)])
        self.assertEqual(same_release[1]["home"], same_release[0]["home"])
        self.assertIn(f"✓ Installed {self.root}/home/.local/bin/ssh", same_release[1]["stdout"])

    def test_bundle_archive_shapes_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.use(platform)
                programs = {name: release.program(name, "1") for name in SSH_COMMANDS}
                shapes = {
                    "nested and modes": {**programs, "share/doc/": None, "share/doc/readme": (b"doc", 0o640), "lib/tool": (b"x", 0o4755), "dir750/": (None, 0o750),
                                         "dir750/x": (b"x", 0o600)},
                    "symlink and hardlink": {**programs, "link:alias=ssh": b"", "hard:copy=ssh-keygen": b""},
                    "dot prefix": {f"./{name}": data for name, data in programs.items()},
                    "later member wins": {"ssh": b"first", **programs},
                    "link to directory": {**programs, "dir/": None, "link:dirlink=dir": b""},
                    "write through link": {**programs, "link:dirlink=.": b"", "dirlink/x": b"y"},
                    "hardlink to nothing": {**programs, "hard:copy=missing": b""},
                    "symlink dotdot component": {**programs, "a/../b": b"x"},
                    "absolute symlink": {**programs, "link:abs=/etc": b""},
                }
                for name, members in shapes.items():
                    with self.subTest(shape=name):
                        result = self.compare(["ssh"], [(lambda members=members: self.build(members=members), 1 if name in ("write through link", "hardlink to nothing", "symlink dotdot component", "absolute symlink") else 0)])
                        self.assertEqual(self.states(result[0]), ["failed"] if result[0]["stderr"] and "Skipping" in "".join(result[0]["stderr"]) else ["applied"], name)
                zipped = self.compare(["ssh"], [(lambda: self.build(extension="zip"), 0)])
                self.assertEqual(self.states(zipped[0]), ["applied"])
                self.assertIn(f"↓ Downloading ssh-1.2.3-{self.triple}.zip ...", zipped[0]["stdout"])

    def test_only_the_five_newest_releases_are_searched_like_python(self):
        self.use("darwin")
        tags = [(f"release-{index:040x}", f"2026-01-0{9 - index}T00:00:00Z") for index in range(6)]

        def listed_in(position: int):
            def serve():
                self.feed(BUILD, tags)
                for index, (tag, _) in enumerate(tags):
                    if index == position:
                        self.build(tag=tag, feed=False)
            return serve

        for position in (4, 5):
            result = self.compare(["ssh"], [(listed_in(position), 0 if position == 4 else 1)])
            self.assertEqual(self.states(result[0]), ["applied"] if position == 4 else ["failed"])
        found = self.compare(["ssh"], [(listed_in(2), 0)])
        self.assertIn(f"release-{2:040x}", "".join(found[0]["home"][".local/share/ssh/current"]))

    def test_mold_installs_its_locked_tar_xz_release_like_python(self):
        self.use("linux")
        tag, top = "mold-musl-3.0.0-967cac2", f"mold-3.0.0-{self.arch}-linux-musl"
        body = archived({f"{top}/bin/mold": release.program("mold", "3.0.0"), f"link:{top}/bin/ld.mold=mold": None,
                         f"link:{top}/libexec/mold/ld=../../bin/mold": None, f"{top}/share/doc/mold/LICENSE": (b"license\n", 0o644)})
        document = json.loads(self.lock.read_text())
        document["tools"]["mold"] = {"repository": "joshuarli/mold", "tag": tag, "product": "mold", "version": "3.0.0",
                                     "assets": {self.triple: {"name": f"{top}.tar.xz", "size": len(body), "sha256": digest(body)}}}
        self.lock.write_text(json.dumps(document))
        def served():
            self.put(f"https://github.com/joshuarli/mold/releases/download/{tag}/{top}.tar.xz", body)

        steps = self.compare(["mold"], [(served, 0), (lambda: None, 0)])
        self.assertEqual([self.states(step) for step in steps], [["applied"], ["applied"]])
        self.assertEqual(self.details(steps[1]), [f"mold {digest(body)[:12]} is current"])
        cache = self.root / f"home/.local/share/buildlib/cache/mold/{digest(body)}/bin"
        self.assertEqual(steps[0]["home"][".local/bin/mold"], ("link", str(cache / "mold")))
        self.assertEqual(steps[0]["home"][".local/bin/ld.mold"], ("link", "mold"))
        self.assertEqual(steps[1]["home"], steps[0]["home"])


    def host(self, system: str, machine: str):
        """Emulate a host the harness has no preset for."""
        self._script("bin/uname", f"#!/bin/sh\ncase \"$1\" in -s) echo {system} ;; -m) echo {machine} ;; *) exec /usr/bin/uname \"$@\" ;; esac\n")
        self.setenv("SYNC_TEST_UNAME", f"{system} {machine}")

    def fake_gh(self, tags: list[str] | None = None, *, listing: bool = True):
        """Put a `gh` on PATH that logs its arguments, lists `tags` and serves files from `gh-served/TAG/NAME`."""
        served = self.root / "gh-served"
        served.mkdir(exist_ok=True)
        (self.root / "gh-tags").write_text("".join(f"{tag}\n" for tag in tags or []))
        for name in ("gh-list-fail",):
            (self.root / name).unlink(missing_ok=True)
        if not listing:
            (self.root / "gh-list-fail").write_text("")
        self._script("bin/gh", f"""#!/bin/sh
printf 'gh %s\\n' "$*" >> '{self.commands}'
case "$1 $2" in
  "release list") [ ! -f '{self.root}/gh-list-fail' ] || exit 1; cat '{self.root}/gh-tags'; exit 0 ;;
  "release download") [ -f '{served}'/"$3"/"$7" ] || exit 1; cp '{served}'/"$3"/"$7" "$9"/"$7"; exit 0 ;;
esac
exit 2
""")

    def gh_serve(self, tag: str, name: str, body: bytes | None):
        directory = self.root / "gh-served" / tag
        directory.mkdir(parents=True, exist_ok=True)
        if body is None:
            (directory / name).unlink(missing_ok=True)
        else:
            (directory / name).write_bytes(body)

    def bctl_release(self, tag: str = f"release-{SHA}", version: str = "1.0.0", *, tags: list[str] | None = None, members: dict[str, Any] | None = None,
                     sums_lines: dict[str, str] | None = None, sums_digest: str = "", image: bytes = b"image", image_fail: bool = False,
                     doctor_fail: bool = False, archive: bytes | None = None, serve_image: bool = True):
        """Serve a bctl release through the fake gh: its archive, image zip and SHA256SUMS."""
        self.fake_gh(tags if tags is not None else [tag])
        top = f"bctl-{version}-{self.triple}"
        script = ("#!/bin/sh\n"
                  f"printf 'bctl %s\\n' \"$*\" >> '{self.commands}'\n"
                  f"[ \"$1 $2\" != 'image pull' ] || {{ cksum \"$5\" >> '{self.commands}'; [ ! -f '{self.root}/image-fail' ] || exit 3; }}\n"
                  f"[ \"$1\" != doctor ] || [ ! -f '{self.root}/doctor-fail' ] || exit 4\n").encode()
        content = {f"{top}/bin/bctl": script, f"{top}/share/note": (b"note", 0o644)} if members is None else members
        packed = archive if archive is not None else archived(content)
        image_name = f"base-image-{self.triple}.zip"
        lines = {f"{top}.tar.xz": sums_digest or digest(packed), image_name: digest(image)} if sums_lines is None else sums_lines
        self.gh_serve(tag, f"SHA256SUMS-{self.triple}", "".join(f"{value}  {name}\n" for name, value in lines.items()).encode())
        self.gh_serve(tag, f"{top}.tar.xz", packed)
        self.gh_serve(tag, image_name, image if serve_image else None)
        for name, flag in (("image-fail", image_fail), ("doctor-fail", doctor_fail)):
            (self.root / name).unlink(missing_ok=True)
            if flag:
                (self.root / name).write_text("")

    def test_bctl_installs_repeats_replaces_and_prunes_like_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.bctl_installs_repeats_replaces_and_prunes_like_python_on(platform)

    def bctl_installs_repeats_replaces_and_prunes_like_python_on(self, platform: str):
        self.use(platform)
        data = self.root / "home/.local/share/bctl"
        second = f"release-{OTHER}"
        old = data / "releases" / f"release-{'c' * 40}-{self.triple}"
        stale = data / "releases/.bctl.stale"
        keep = data / "releases/notes"

        def fresh():
            self.bctl_release()
            for directory in (old / "bin", stale, keep):
                directory.mkdir(parents=True)

        def repeat():
            pass

        def newer():
            self.bctl_release(second, "2.0.0", tags=[second, f"release-{SHA}"])

        def forgotten():
            (self.root / "home/.local/state/dl/bctl").unlink()

        steps = self.compare(["bctl"], [(fresh, 0), (repeat, 0), (newer, 0), (forgotten, 0)])
        home = steps[0]["home"]
        top = f"bctl-1.0.0-{self.triple}"
        release_dir = f"{data}/releases/release-{SHA}-{self.triple}"
        self.assertEqual(self.states(steps[0]), ["applied"], platform)
        self.assertEqual(home[".local/share/bctl/current"], ("link", release_dir))
        self.assertEqual(home[".local/bin/bctl"], ("link", f"{data}/current/bin/bctl"))
        self.assertEqual(home[".local/state/dl/bctl"], ("record", f"release-{SHA}/{top}.tar.xz\n"))
        self.assertEqual(home[f".local/share/bctl/releases/release-{SHA}-{self.triple}/bin/bctl"][:2], ("file", 0o755))
        self.assertEqual(home[f".local/share/bctl/releases/release-{SHA}-{self.triple}/share/note"][:2], ("file", 0o644))
        self.assertNotIn(".local/share/bctl/releases/.bctl.stale", home)
        self.assertNotIn(f".local/share/bctl/releases/release-{'c' * 40}-{self.triple}", home)
        self.assertIn(".local/share/bctl/releases/notes", home)
        self.assertIn(f"✓ Installed {self.root}/home/.local/bin/bctl (release-{SHA})", steps[0]["stdout"])
        self.assertIn(f"↓ Downloading base-image-{self.triple}.zip ...", steps[0]["stdout"])
        self.assertTrue(any(line.startswith("bctl image pull base-image --archive ") for line in steps[0]["commands"]))
        self.assertIn("bctl doctor", steps[0]["commands"])
        self.assertEqual(steps[1]["home"], home)
        self.assertIn(f"· bctl is current (release-{SHA})", steps[1]["stdout"])
        self.assertFalse(any(line.startswith("bctl ") for line in steps[1]["commands"]))
        self.assertEqual(steps[2]["home"][".local/share/bctl/current"], ("link", f"{data}/releases/{second}-{self.triple}"))
        self.assertNotIn(f".local/share/bctl/releases/release-{SHA}-{self.triple}", steps[2]["home"])
        self.assertIn(f"✓ Installed {self.root}/home/.local/bin/bctl ({second})", steps[2]["stdout"])
        self.assertEqual(steps[3]["home"], steps[2]["home"])

    def test_bctl_keeps_a_release_a_running_process_uses_like_python(self):
        self.use("linux")
        data = self.root / "home/.local/share/bctl"
        busy = data / "releases" / f"release-{'d' * 40}-{self.triple}"
        idle = data / "releases" / f"release-{'e' * 40}-{self.triple}"
        runner = {}

        def fresh():
            self.bctl_release()
            (busy / "bin").mkdir(parents=True)
            (idle / "bin").mkdir(parents=True)
            runner["process"] = subprocess.Popen(["sh", "-c", "sleep 60; true", "sh", f"{busy}/bin/bctl"])
            self.addCleanup(runner["process"].kill)

        try:
            steps = self.compare(["bctl"], [(fresh, 0)])
        finally:
            runner["process"].kill()
            runner["process"].wait()
        self.assertIn(f".local/share/bctl/releases/release-{'d' * 40}-{self.triple}", steps[0]["home"])
        self.assertNotIn(f".local/share/bctl/releases/release-{'e' * 40}-{self.triple}", steps[0]["home"])
        self.assertIn(f"· keeping release-{'d' * 40}-{self.triple}: a running bctl process uses it", steps[0]["stdout"])
        self.assertIn(f"D\t{busy}", steps[0]["home"][".local/state/sync/dl-owned"][2])

    def test_bctl_refusals_and_kept_installs_match_python(self):
        self.use("linux")
        asset = f"bctl-1.0.0-{self.triple}.tar.xz"
        top = f"bctl-1.0.0-{self.triple}"
        script = release.program("bctl", "x")
        refusals = {
            "bad digest": (lambda: self.bctl_release(sums_digest="1" * 64), f"{asset} checksum mismatch"),
            "unlisted": (lambda: self.bctl_release(sums_lines={f"{top}.tar.xz": "0" * 64, f"base-image-{self.triple}.zip": "0" * 64}, archive=b""),
                         f"{asset} checksum mismatch"),
            "no archive": (lambda: self.bctl_release(sums_lines={f"base-image-{self.triple}.zip": "0" * 64}), None),
            "two images": (lambda: self.bctl_release(sums_lines={f"{top}.tar.xz": "0" * 64, f"a-{self.triple}.zip": "0" * 64,
                                                                f"b-{self.triple}.zip": "0" * 64}), None),
            "download": (lambda: (self.bctl_release(), self.gh_serve(f"release-{SHA}", asset, None)), f"{asset} download failed"),
            "invalid path": (lambda: self.bctl_release(members={f"{top}/bin/bctl": script, "../evil": b"x"}), f"{asset} contains an invalid path"),
            "unextractable": (lambda: self.bctl_release(members={f"{top}/bin/bctl": script, "fifo:pipe": b""}), f"{asset} could not be extracted"),
            "two tops": (lambda: self.bctl_release(members={f"{top}/bin/bctl": script, "extra": b"x"}), f"{asset} is missing the bctl bundle"),
            "no program": (lambda: self.bctl_release(members={f"{top}/bin/other": script}), f"{asset} is missing the bctl bundle"),
            "not executable": (lambda: self.bctl_release(members={f"{top}/bin/bctl": (script, 0o644)}), f"{asset} is missing the bctl bundle"),
            "top is a file": (lambda: self.bctl_release(members={top: script}), f"{asset} is missing the bctl bundle"),
            "top is a link": (lambda: self.bctl_release(members={f"link:{top}=.": b""}), f"{asset} is missing the bctl bundle"),
            "image download": (lambda: self.bctl_release(serve_image=False), f"{asset} is missing the bctl bundle"),
            "image pull": (lambda: self.bctl_release(image_fail=True), f"{asset} is missing the bctl bundle"),
            "doctor": (lambda: self.bctl_release(doctor_fail=True), f"{asset} is missing the bctl bundle"),
            "release gone": (lambda: self.fake_gh([]), None),
            "listing fails": (lambda: self.fake_gh([f"release-{SHA}"], listing=False), None),
        }
        for name, (prepare, fragment) in refusals.items():
            with self.subTest(refusal=name):
                refused = self.compare(["bctl"], [(prepare, 1)])
                self.assertEqual(self.states(refused[0]), ["failed"], name)
                if fragment is not None:
                    self.assertIn(fragment, self.details(refused[0])[0], name)
                self.assertNotIn(".local/bin/bctl", refused[0]["home"], name)
        for name in ("release gone", "listing fails", "no archive", "two images"):
            with self.subTest(kept=name):
                kept = self.compare(["bctl"], [(lambda: self.bctl_release(), 0), (refusals[name][0], 0)])
                self.assertIn("! Warning: keeping installed bctl (", "\n".join(kept[1]["stderr"]), name)
                self.assertEqual(kept[1]["home"], kept[0]["home"], name)
        self.assertIn("no release found; is gh authenticated?", self.details(self.compare(["bctl"], [(refusals["release gone"][0], 1)])[0])[0])
        self.assertIn("has no", self.details(self.compare(["bctl"], [(refusals["two images"][0], 1)])[0])[0])
        image = self.compare(["bctl"], [(lambda: self.bctl_release(image_fail=True), 1)])
        self.assertEqual([line for line in image[0]["stderr"] if line.startswith("! bctl image failed")], [f"! bctl image failed for release-{SHA}; keeping the installed release"])

    def test_bctl_unsupported_hosts_are_refused_like_python(self):
        self.host("Linux", "aarch64")
        refused = self.compare(["bctl"], [(lambda: self.fake_gh([f"release-{SHA}"]), 1)])
        self.assertIn("no bctl release for linux/aarch64", self.details(refused[0])[0])

    @unittest.skipIf(xsh_prepared.updating(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        source = xsh_prepared.FIXTURES / self.fixture.module / "XshArchiveToolsTests.test_bctl_unsupported_hosts_are_refused_like_python.json"
        recorded = json.loads(source.read_text())
        self.host("Linux", "aarch64")
        observation = self.recorded(self.trace("xsh", ["bctl"], [(lambda: self.fake_gh([f"release-{SHA}"]), 1)])[0])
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

    def test_bctl_without_gh_is_unchecked_like_python(self):
        self.use("linux")
        tools = self.root / "minimal-bin"
        tools.mkdir()
        for name in ("sh", "dirname", "cat", "mkdir", "mv", "rm", "ls", "env", "cksum", "printf", "date", "sleep", "tr", "head", "sed", "ps", "cp"):
            for directory in ("/bin", "/usr/bin"):
                if (Path(directory) / name).exists() and not (tools / name).exists():
                    (tools / name).symlink_to(Path(directory) / name)
        (tools / "uname").symlink_to(self.root / "bin/uname")
        self.setenv("PATH", str(tools))
        refused = self.compare(["bctl"], [(lambda: None, 1)])
        self.assertIn("joshuarli/bctl is private and gh is not installed", self.details(refused[0])[0])

        def installed():
            launcher = self.root / "home/.local/bin/bctl"
            launcher.parent.mkdir(parents=True, exist_ok=True)
            launcher.write_text("#!/bin/sh\n")
            launcher.chmod(0o755)

        kept = self.compare(["bctl"], [(installed, 0)])
        self.assertIn("! Warning: keeping installed bctl (joshuarli/bctl is private and gh is not installed; will retry next run)", kept[0]["stderr"])


    def ctrs_release(self, *, tag: str = f"release-{SHA}", pin: dict[str, Any] | None = None, sums_digest: str = "", archives: dict[str, bytes] | None = None,
                     serve: bool = True, sums: bool = True, status: dict[str, int] | None = None, guest: bytes | None = None,
                     digests: dict[str, str] | None = None, raw_pin: bytes | None = None, form: str = "zip"):
        """Serve a ctrs release and write its pin; `pin` overrides keys (None deletes one) and `archives` replaces served assets."""
        triple = self.triple
        base = f"https://github.com/joshuarli/ctrs/releases/download/{tag}/"
        guest_form = "tar.gz" if form == "zip" else "tar.xz"
        binary, init, guest_name = f"ctrs-{triple}.{form}", f"ctrs-init-{triple}.{form}", f"ctrs-guest.{guest_form}"
        guest_files = {"Image": b"image", "initramfs.cpio": b"cpio", "data.img": b"data"}
        bodies = {binary: archived({f"ctrs-{triple}": release.program("ctrs", tag)}, form),
                  init: archived({f"ctrs-init-{triple}": release.program("ctrs-init", tag)}, form),
                  guest_name: guest if guest is not None else (gzipped(guest_files) if form == "zip" else archived(guest_files))}
        bodies.update(archives or {})
        listed = {name: (digests or {}).get(name, digest(body)) for name, body in bodies.items()}
        document: dict[str, Any] = {
            "schema": 1, "repo": "joshuarli/ctrs", "tag": tag, "release_url": base,
            "targets": {"aarch64-unknown-linux-musl": {"binary": {"archive": "ctrs-aarch64-unknown-linux-musl.zip", "sha256": "0" * 64}},
                        triple: {"binary": {"archive": binary, "sha256": listed[binary]}, "init": {"archive": init, "sha256": listed[init]}}
                        if "linux" in triple else {"binary": {"archive": binary, "sha256": listed[binary]}}},
            "guest": {"archive": guest_name, "sha256": listed[guest_name]},
        }
        for key, value in (pin or {}).items():
            if value is None:
                document.pop(key)
            else:
                document[key] = value
        location = self.root / "ctrs.pin.json"
        location.write_bytes(raw_pin if raw_pin is not None else json.dumps(document).encode())
        self.setenv("USR_CTRS_RELEASE_PIN", str(location))
        if serve:
            for name, body in bodies.items():
                if status is not None and name in status:
                    self.refuse(f"{base}{name}", status[name])
                else:
                    self.put(f"{base}{name}", body)
        if sums:
            self.put(f"{base}SHA256SUMS", "".join(f"{(sums_digest or value)}  {name}\n" for name, value in listed.items()).encode())

    def ctrs_codesign(self, *, verify: int = 0, entitled: bool = True, entitlement_status: int = 0):
        """A `codesign` for ctrs that logs, answers `--verify` with `verify` and `-d --entitlements` with the virtualization entitlement."""
        self._script("bin/codesign", f"""#!/bin/sh
printf 'codesign %s\\n' "$*" >> '{self.commands}'
case "$1" in
  --verify) exit {verify} ;;
  -d) {'printf "<key>com.apple.security.virtualization</key>\\n"' if entitled else 'printf "<plist/>\\n"'}; exit {entitlement_status} ;;
esac
""")

    def test_ctrs_installs_repeats_and_replaces_like_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.ctrs_installs_repeats_and_replaces_like_python_on(platform)

    def test_ctrs_installs_tar_xz_like_python(self):
        def prepare():
            self.ctrs_codesign()
            self.ctrs_release(form="tar.xz")

        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.use(platform)
                installed = self.compare(["ctrs"], [(prepare, 0)])[0]
                self.assertEqual(self.states(installed), ["applied"])
                self.assertIn(f"↓ Downloading ctrs-{self.triple}.tar.xz ...", installed["stdout"])

    def ctrs_installs_repeats_and_replaces_like_python_on(self, platform: str):
        self.use(platform)
        home = self.root / "home"
        guest = home / ".local/share/ctrs/guest"
        second = f"release-{OTHER}"

        def fresh():
            self.ctrs_codesign()
            self.ctrs_release()

        def repeat():
            pass

        def newer():
            self.ctrs_release(tag=second)

        def damaged():
            ((guest / "Image") if platform == "darwin" else (home / ".local/bin/ctrs-init")).unlink()

        def foreign_client():
            (home / ".local/bin/ctrs-client").unlink()
            (home / ".local/bin/ctrs-client").symlink_to("elsewhere")

        steps = self.compare(["ctrs"], [(fresh, 0), (repeat, 0), (newer, 0), (damaged, 0), (foreign_client, 0), (repeat, 0)])
        first = steps[0]["home"]
        self.assertEqual(self.states(steps[0]), ["applied"], platform)
        self.assertEqual(first[".local/bin/ctrs-client"], ("link", "ctrs"))
        self.assertEqual(first[".local/bin/ctrs"], ("file", 0o755, digest(release.program("ctrs", f"release-{SHA}"))))
        self.assertIn(f"✓ Installed {home}/.local/bin/ctrs (release-{SHA})", steps[0]["stdout"])
        self.assertIn(f"↓ Downloading ctrs-{self.triple}.zip ...", steps[0]["stdout"])
        self.assertTrue(first[".local/state/dl/ctrs"][1].startswith(f"release-{SHA}:{self.triple}:ctrs-{self.triple}.zip="))
        if platform == "darwin":
            self.assertEqual([first[f".local/share/ctrs/guest/{name}"][0] for name in ("Image", "initramfs.cpio", "data.img")], ["file"] * 3)
            self.assertIn("↓ Downloading ctrs-guest.tar.gz ...", steps[0]["stdout"])
            self.assertTrue(any(line.startswith("codesign --verify --strict ") for line in steps[0]["commands"]))
            self.assertTrue(any(line.startswith("codesign -d --entitlements :- ") for line in steps[0]["commands"]))
            self.assertNotIn(".local/bin/ctrs-init", first)
        else:
            self.assertEqual(first[".local/bin/ctrs-init"][:2], ("file", 0o755))
            self.assertEqual(steps[0]["commands"], [])
            self.assertNotIn(".local/share/ctrs", first)
        self.assertEqual(steps[1]["home"], first)
        self.assertIn(f"· ctrs is current ({'release-' + SHA})", steps[1]["stdout"])
        self.assertEqual([line for line in steps[1]["stdout"] if line.startswith(("✓", "↓"))], [])
        self.assertIn(f"✓ Installed {home}/.local/bin/ctrs ({second})", steps[2]["stdout"])
        self.assertIn(f"✓ Installed {home}/.local/bin/ctrs ({second})", steps[3]["stdout"] + ["✓ Installed " + f"{home}/.local/bin/ctrs ({second})"])
        self.assertEqual(steps[4]["home"][".local/bin/ctrs-client"], ("link", "ctrs"))
        self.assertEqual(steps[5]["home"], steps[4]["home"])

    def test_ctrs_pin_and_release_refusals_match_python(self):
        self.use("linux")
        triple = self.triple
        binary = f"ctrs-{triple}.zip"
        bad = "0" * 64
        archive_entry = {"archive": binary, "sha256": bad}
        refusals: dict[str, tuple[Any, str]] = {
            "unreadable": (lambda: self.ctrs_release(raw_pin=b""), "cannot read the ctrs release pin"),
            "not json": (lambda: self.ctrs_release(raw_pin=b"{"), "cannot read the ctrs release pin"),
            "not an object": (lambda: self.ctrs_release(raw_pin=b"[]"), "the pin needs exactly schema, repo, tag, release_url, targets and guest"),
            "extra key": (lambda: self.ctrs_release(pin={"extra": 1}), "the pin needs exactly schema, repo, tag, release_url, targets and guest"),
            "missing key": (lambda: self.ctrs_release(pin={"guest": None}), "the pin needs exactly schema, repo, tag, release_url, targets and guest"),
            "schema": (lambda: self.ctrs_release(pin={"schema": 2}), "unsupported schema"),
            "repo": (lambda: self.ctrs_release(pin={"repo": "x/y"}), "repo must be joshuarli/ctrs"),
            "tag": (lambda: self.ctrs_release(pin={"tag": "v1"}), "tag must be a release-<commit> prerelease"),
            "tag type": (lambda: self.ctrs_release(pin={"tag": 7}), "tag must be a release-<commit> prerelease"),
            "url scheme": (lambda: self.ctrs_release(pin={"release_url": "ftp://x/"}), "release_url must be an http(s) URL ending in /"),
            "url slash": (lambda: self.ctrs_release(pin={"release_url": "https://x"}), "release_url must be an http(s) URL ending in /"),
            "targets empty": (lambda: self.ctrs_release(pin={"targets": {}}), "targets must be a non-empty object"),
            "targets type": (lambda: self.ctrs_release(pin={"targets": []}), "targets must be a non-empty object"),
            "target type": (lambda: self.ctrs_release(pin={"targets": {triple: 1}}), f"target {triple} needs a binary and at most an init asset"),
            "target no binary": (lambda: self.ctrs_release(pin={"targets": {triple: {"init": archive_entry}}}), f"target {triple} needs a binary and at most an init asset"),
            "target extra": (lambda: self.ctrs_release(pin={"targets": {triple: {"binary": archive_entry, "x": 1}}}), f"target {triple} needs a binary and at most an init asset"),
            "asset type": (lambda: self.ctrs_release(pin={"targets": {triple: {"binary": 1}}}), f"target {triple} binary: each asset needs exactly an archive and a sha256"),
            "asset keys": (lambda: self.ctrs_release(pin={"targets": {triple: {"binary": {"archive": binary}}}}),
                           f"target {triple} binary: each asset needs exactly an archive and a sha256"),
            "asset name type": (lambda: self.ctrs_release(pin={"targets": {triple: {"binary": {"archive": 5, "sha256": bad}}}}),
                                f"target {triple} binary: asset name 5 is not a plain release file name"),
            "asset name null": (lambda: self.ctrs_release(pin={"targets": {triple: {"binary": {"archive": None, "sha256": bad}}}}),
                                f"target {triple} binary: asset name None is not a plain release file name"),
            "asset name slash": (lambda: self.ctrs_release(pin={"targets": {triple: {"binary": {"archive": "a/b", "sha256": bad}}}}),
                                 f"target {triple} binary: asset name 'a/b' is not a plain release file name"),
            "asset name dot": (lambda: self.ctrs_release(pin={"targets": {triple: {"binary": {"archive": ".x", "sha256": bad}}}}),
                               f"target {triple} binary: asset name '.x' is not a plain release file name"),
            "asset name empty": (lambda: self.ctrs_release(pin={"targets": {triple: {"binary": {"archive": "", "sha256": bad}}}}),
                                 f"target {triple} binary: asset name '' is not a plain release file name"),
            "asset digest": (lambda: self.ctrs_release(pin={"targets": {triple: {"binary": {"archive": binary, "sha256": "ABC"}}}}),
                             f"target {triple} binary: asset {binary} has no SHA256SUMS sha256"),
            "init asset": (lambda: self.ctrs_release(pin={"targets": {triple: {"binary": archive_entry, "init": {"archive": "q"}}}}),
                           f"target {triple} init: each asset needs exactly an archive and a sha256"),
            "guest asset": (lambda: self.ctrs_release(pin={"guest": {"archive": "ctrs-guest.tar.gz"}}),
                            "guest: each asset needs exactly an archive and a sha256"),
            "no host target": (lambda: self.ctrs_release(pin={"targets": {"aarch64-unknown-linux-musl": {"binary": archive_entry}}}),
                               f"release-{SHA} publishes no ctrs release for linux/x86_64"),
            "no init": (lambda: self.ctrs_release(pin={"targets": {triple: {"binary": archive_entry}}}),
                        f"release-{SHA} pins no {triple} engine or agent asset"),
            "no sums": (lambda: self.ctrs_release(sums=False), "SHA256SUMS"),
            "unlisted": (lambda: self.ctrs_release(sums_digest="1" * 64), f"does not list ctrs-{triple}.zip with the pinned digest"),
            "download": (lambda: self.ctrs_release(status={binary: 404}), f"{binary} download failed"),
            "unserved": (lambda: self.ctrs_release(serve=False), f"{binary} download failed"),
            "served digest": (lambda: self.ctrs_release(archives={binary: b"changed"}, digests={binary: digest(b"pinned")}),
                              f"{binary} does not match the digest in the ctrs release pin"),
            "member": (lambda: self.ctrs_release(archives={binary: archived({"other": b"x"}, "zip")}), f"{binary} does not contain ctrs-{triple}"),
            "not a zip": (lambda: self.ctrs_release(archives={binary: b"plain"}), f"{binary} does not contain ctrs-{triple}"),
        }
        for name, (prepare, fragment) in refusals.items():
            with self.subTest(refusal=name):
                refused = self.compare(["ctrs"], [(prepare, 1)])
                self.assertEqual(self.states(refused[0]), ["failed"], name)
                self.assertIn(fragment, self.details(refused[0])[0], name)
                self.assertNotIn(".local/bin/ctrs", refused[0]["home"], name)
        self.setenv("USR_CTRS_RELEASE_PIN", "relative.json")
        relative = self.compare(["ctrs"], [(lambda: self.setenv("USR_CTRS_RELEASE_PIN", "relative.json"), 1)])
        self.assertIn("USR_CTRS_RELEASE_PIN must be an absolute path", self.details(relative[0])[0])
        self.env.pop("USR_CTRS_RELEASE_PIN")
        self.xsh_env.pop("USR_CTRS_RELEASE_PIN")
        default = self.compare(["ctrs"], [(lambda: None, 1)])
        self.assertIn(f"cannot read the ctrs release pin {self.root}/tools/sync/ctrs.pin.json", self.details(default[0])[0])

    def test_ctrs_darwin_guest_and_signature_refusals_match_python(self):
        self.use("darwin")
        triple = self.triple
        guests = {"guest files": gzipped({"Image": b"i"}), "guest not a tarball": b"plain"}
        for name, body in guests.items():
            with self.subTest(refusal=name):
                directory = self.root / name
                directory.mkdir()
                archive = directory / "ctrs-guest.tar.gz"
                archive.write_bytes(body)
                probe = subprocess.run(["tar", "-xzf", str(archive), "-C", str(directory), "Image", "initramfs.cpio", "data.img"],
                                       env=self.xsh_env, capture_output=True, text=True, timeout=10)
                self.assertNotEqual(probe.returncode, 0)
                diagnostics = probe.stderr.splitlines()
                self.assertTrue(diagnostics)

                def prepare_guest(guest: bytes = body) -> None:
                    self.ctrs_codesign()
                    self.ctrs_release(guest=guest)

                step, = self.trace("xsh", ["ctrs"], [(prepare_guest, 1)])
                self.assertEqual(step["stderr"][:len(diagnostics)], diagnostics)
                recorded = self.recorded(step)
                recorded["stderr"] = [f"<tar: {name}>", *recorded["stderr"][len(diagnostics):]]
                self.fixture.check(recorded)
                self.assertIn("ctrs-guest.tar.gz does not hold Image, initramfs.cpio, data.img", self.details(step)[0])
                self.assertNotIn(".local/bin/ctrs", step["home"])
                self.assertNotIn(".local/state/dl/ctrs", step["home"])
        refusals: dict[str, tuple[Any, str]] = {
            "signature": (lambda: (self.ctrs_codesign(verify=1), self.ctrs_release()), "the release binary's signature does not verify"),
            "entitlement": (lambda: (self.ctrs_codesign(entitled=False), self.ctrs_release()),
                            "the release binary lacks the com.apple.security.virtualization entitlement"),
            "entitlement status": (lambda: (self.ctrs_codesign(entitlement_status=1), self.ctrs_release()),
                                   "the release binary lacks the com.apple.security.virtualization entitlement"),
            "member": (lambda: (self.ctrs_codesign(), self.ctrs_release(archives={f"ctrs-{triple}.zip": archived({"x": b"x"}, "zip")})),
                       f"ctrs-{triple}.zip does not contain ctrs-{triple}"),
        }
        for name, (prepare, fragment) in refusals.items():
            with self.subTest(refusal=name):
                refused = self.compare(["ctrs"], [(prepare, 1)])
                self.assertIn(fragment, self.details(refused[0])[0], name)
                self.assertNotIn(".local/bin/ctrs", refused[0]["home"], name)
                self.assertNotIn(".local/state/dl/ctrs", refused[0]["home"], name)
        tools = self.root / "minimal-bin"
        tools.mkdir()
        for name in ("sh", "dirname", "cat", "mkdir", "mv", "rm", "ls", "env", "cksum", "printf", "date", "sleep", "tr", "head", "sed", "tar", "gzip"):
            for directory in ("/bin", "/usr/bin"):
                if (Path(directory) / name).exists() and not (tools / name).exists():
                    (tools / name).symlink_to(Path(directory) / name)
        (tools / "uname").symlink_to(self.root / "bin/uname")
        self.setenv("PATH", str(tools))
        no_codesign = self.compare(["ctrs"], [(lambda: self.ctrs_release(), 1)])
        self.assertIn("codesign is required to verify the signed release binary", self.details(no_codesign[0])[0])
        (tools / "codesign").symlink_to(self.root / "bin/codesign")
        (tools / "tar").unlink()
        no_tar = self.compare(["ctrs"], [(lambda: (self.ctrs_codesign(), self.ctrs_release()), 1)])
        self.assertIn("ctrs-guest.tar.gz does not hold Image, initramfs.cpio, data.img", self.details(no_tar[0])[0])

    def test_ctrs_guest_directory_override_and_probe_match_python(self):
        self.use("darwin")
        elsewhere = self.root / "guest-elsewhere"
        self.setenv("CTRS_GUEST_DIR", str(elsewhere))

        def fresh():
            shutil.rmtree(elsewhere, ignore_errors=True)
            self.ctrs_codesign()
            self.ctrs_release()

        steps = self.compare(["ctrs"], [(fresh, 0), (lambda: None, 0), (lambda: (elsewhere / "Image").unlink(), 0)])
        self.assertEqual((elsewhere / "Image").read_text(), "image")
        self.assertEqual(self.states(steps[0]), ["applied"])
        self.assertNotIn(".local/share/ctrs/guest/Image", steps[0]["home"])


    def ffmpeg_release(self, tag: str = R1, *, configure=None, tags: list[tuple[str, str]] | None = None, feed: bool = True, body: bytes | None = None,
                       sums_digest: str = "", sums: bool = True, status: int = 0, version: str = "9.0.2", listed: bool = True, manifest: bytes | None = None,
                       etag: str = '"one"', extra_sums: dict[str, str] | None = None) -> RuntimeSpec:
        """Serve an ffmpeg-build runtime release: feed, archive, SHA256SUMS and release manifest; `configure` edits the archive spec first."""
        spec = RuntimeSpec(self.platform, tag, version)
        if configure:
            configure(spec)
        base = f"https://github.com/{FFMPEG}/releases/download/{tag}"
        if feed:
            self.feed(FFMPEG, tags or [(tag, "2026-01-02T00:00:00Z")])
        packed = body if body is not None else spec.build()
        location = f"{base}/{spec.asset.replace('+', '%2B')}"
        if status:
            self.refuse(location, status)
        else:
            self.put(location, packed, etag=etag)
        document = manifest if manifest is not None else json.dumps(spec.release_manifest).encode()
        self.put(f"{base}/{spec.manifest_name()}", document)
        if sums:
            lines = {spec.manifest_name(): digest(document)} if spec.build_tag else {}
            if listed:
                lines[spec.asset] = sums_digest or digest(packed)
            self.sums(base, lines | (extra_sums or {}))
        return spec

    def ffmpeg_files(self, tag: str = R1) -> Path:
        return self.root / "home/.local/share/ffmpeg/releases" / f"{tag}-{self.triple}-runtime"

    def test_ffmpeg_installs_repeats_and_replaces_like_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.ffmpeg_installs_repeats_and_replaces_like_python_on(platform)

    def ffmpeg_installs_repeats_and_replaces_like_python_on(self, platform: str):
        self.use(platform)
        home = self.root / "home"

        def fresh():
            self.ffmpeg_release()

        def newer():
            self.ffmpeg_release(R2, tags=[(R2, "2026-02-02T00:00:00Z"), (R1, "2026-01-02T00:00:00Z")])

        def damaged():
            library = self.ffmpeg_files(R2) / ("lib/libavcodec.63.1.102.dylib" if platform == "darwin" else "lib/libavcodec.so.63.1.102")
            library.write_bytes(library.read_bytes() + b"x")

        def forgotten():
            (home / ".local/state/dl/ffmpeg").unlink()
            (home / ".local/bin/ffprobe").unlink()

        steps = self.compare(["ffmpeg"], [(fresh, 0), (lambda: None, 0), (newer, 0), (damaged, 0), (forgotten, 0)])
        self.assertEqual(self.states(steps[0]), ["applied"])
        self.assertEqual(steps[1]["stdout"], [f"· ffmpeg is current ({R1})"])
        self.assertIn(f".local/share/ffmpeg/releases/{R1}-{self.triple}-runtime/bin/ffprobe", steps[0]["home"])
        self.assertEqual(self.states(steps[2]), ["applied"])
        self.assertEqual(sorted(path.name for path in (home / ".local/share/ffmpeg/releases").iterdir()), [f"{R2}-{self.triple}-runtime"])


    def test_ffmpeg_runtime_problems_and_refusals_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.ffmpeg_runtime_problems_and_refusals_match_python_on(platform)

    def ffmpeg_runtime_problems_and_refusals_match_python_on(self, platform: str):
        self.use(platform)
        triple = self.triple
        asset = f"ffmpeg-runtime-9.0.2-{triple}.tar.xz"
        refusals = {
            "bad digest": (lambda: self.ffmpeg_release(sums_digest="1" * 64), f"{asset} checksum mismatch"),
            "download": (lambda: self.ffmpeg_release(status=500), f"{asset} download failed"),
            "wrong release manifest": (lambda: self.ffmpeg_release(configure=lambda s: s.release_manifest.update(source_revision="f" * 40)), "does not describe"),
            "producer commit": (lambda: self.ffmpeg_release(configure=lambda s: s.manifest_overrides.update(producer={"commit": "f" * 40})), "producer.commit is 'ffffffffffffffffffffffffffffffffffffffff'"),
            "archive name": (lambda: self.ffmpeg_release(configure=lambda s: s.manifest_overrides.update(release={"archive": "other"})), "release.archive is 'other'"),
            "ffmpeg version": (lambda: self.ffmpeg_release(configure=lambda s: s.manifest_overrides.update(sources={"ffmpeg": {"version": "9.0.1"}})), "sources.ffmpeg.version is '9.0.1'"),
            "ffmpeg sources missing": (lambda: self.ffmpeg_release(configure=lambda s: s.manifest_overrides.update(sources={"ffmpeg": 3})), "sources.ffmpeg.version is None"),
            "target": (lambda: self.ffmpeg_release(configure=lambda s: s.manifest_overrides.update(target="other")), "target is 'other'"),
            "profile": (lambda: self.ffmpeg_release(configure=lambda s: s.manifest_overrides.update(profile="full")), "profile is 'full'"),
            "missing library": (lambda: self.ffmpeg_release(configure=lambda s: s.omit.add("libswscale")), "libswscale"),
            "wrong identity": (lambda: self.ffmpeg_release(configure=lambda s: s.identity.update(libavutil="libavutil.so.99" if platform == "linux" else "@rpath/libavutil.99.dylib")),
                               "libavutil"),
            "wrong sha": (lambda: self.ffmpeg_release(configure=lambda s: s.manifest_sha.update(libavcodec="0" * 64)), "libavcodec: sha256 does not match the manifest"),
            "changed library": (lambda: self.ffmpeg_release(configure=lambda s: s.corrupt_after_manifest.add("libavformat")), "libavformat: sha256 does not match the manifest"),
            "missing program": (lambda: self.ffmpeg_release(configure=lambda s: s.programs.pop("ffprobe")), "bin/ffprobe is missing or not a regular file"),
            "program fails": (lambda: self.ffmpeg_release(configure=lambda s: s.programs.update(ffmpeg=b"#!/bin/sh\necho 'libva.so.2: not found' >&2\nexit 3\n")), "ffmpeg does not run"),
            "silent failure": (lambda: self.ffmpeg_release(configure=lambda s: s.programs.update(ffprobe=b"#!/bin/sh\nexit 4\n")), "ffprobe does not run: exit status 4"),
            "bundled libva": (lambda: self.ffmpeg_release(configure=lambda s: setattr(s, "bundled", ("libva",))),
                              "libraries must be exactly" if platform == "darwin" else "libva"),
            "unsafe link": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("lib/evil", "link", "../bin/ffmpeg"))), "not a sibling filename"),
            "absolute link": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("lib/evil", "link", "/etc/passwd"))), "unsafe archive link target: '/etc/passwd'"),
            "escaping link": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("lib/evil", "link", "../../../../x"))), "archive link escapes the root: '../../../../x'"),
            "dangling link": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("lib/evil", "link", "gone"))), "symlink 'ffmpeg-runtime-9.0.2-%s/lib/evil' is dangling" % triple),
            "link cycle": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.extend([("lib/a", "link", "b"), ("lib/b", "link", "a")])), "is cyclic"),
            "link outside lib": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("bin/evil", "link", "ffmpeg"))), "is not directly in lib/"),
            "hard link": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("lib/hard", "hardlink", "bin/ffmpeg"))), "is neither a file, a directory, nor a symlink"),
            "fifo": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("lib/pipe", "fifo", None))), "unsupported member type"),
            "traversal": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("../escape", "raw", b"x"))), "unsafe archive member path: '../escape'"),
            "absolute member": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("/abs/escape", "raw", b"x"))), "unsafe archive member path: '/abs/escape'"),
            "outside top": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("other/x", "raw", b"x"))), "is outside ffmpeg-runtime-9.0.2-%s/" % triple),
            "duplicate": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("bin/ffmpeg", "file", b"again"))), "duplicate member"),
            "below a file": (lambda: self.ffmpeg_release(configure=lambda s: s.extra.append(("bin/ffmpeg/inner", "file", b"x"))), "lies below non-directory"),
        }
        for name, (prepare, fragment) in refusals.items():
            with self.subTest(refusal=name):
                refused = self.compare(["ffmpeg"], [(prepare, 1)])
                self.assertEqual(self.states(refused[0]), ["failed"], name)
                self.assertIn(fragment, self.details(refused[0])[0], name)
                self.assertNotIn(".local/bin/ffmpeg", refused[0]["home"], name)


    def test_ffmpeg_layout_conflicts_pins_and_pruning_match_python(self):
        self.use("linux")
        home = self.root / "home"
        ffmpeg = home / ".local/share/ffmpeg"
        bin_dir = home / ".local/bin"
        triple = self.triple
        elsewhere = self.root / "elsewhere"
        elsewhere.mkdir()

        def seed(prepare):
            def seeded():
                self.ffmpeg_release()
                bin_dir.mkdir(parents=True, exist_ok=True)
                prepare()
            return seeded

        def file_at(path: Path, text: str = "x"):
            def made():
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)
            return made

        def link_at(path: Path, target: Path):
            def made():
                path.parent.mkdir(parents=True, exist_ok=True)
                path.symlink_to(target)
            return made

        def directory_at(path: Path):
            return lambda: path.mkdir(parents=True)

        unmanaged = "is not a dl-managed symlink"
        refused = {
            "launcher file": (file_at(bin_dir / "ffmpeg"), unmanaged),
            "launcher elsewhere": (link_at(bin_dir / "ffprobe", elsewhere), unmanaged),
            "launcher through a missing current": (link_at(bin_dir / "ffmpeg", ffmpeg / "current/bin/other"), unmanaged),
            "releases file": (file_at(ffmpeg / "releases"), f"{ffmpeg}/releases is not a directory"),
            "releases link": (link_at(ffmpeg / "releases", elsewhere), f"{ffmpeg}/releases is not a directory"),
            "current directory": (directory_at(ffmpeg / "current"), f"{ffmpeg}/current is not a dl-managed symlink"),
            "current file": (file_at(ffmpeg / "current"), f"{ffmpeg}/current is not a dl-managed symlink"),
            "release is a file": (file_at(self.ffmpeg_files()), "is not a release directory"),
            "release is a link": (link_at(self.ffmpeg_files(), elsewhere), "is not a release directory"),
            "pin names no release": (file_at(ffmpeg / "pins/player", "nonsense\n"), "pins/player does not name a release"),
        }
        for name, (prepare, fragment) in refused.items():
            with self.subTest(refusal=name):
                result = self.compare(["ffmpeg"], [(seed(prepare), 1)])
                self.expect_failure(result[0], fragment)

        def retired():
            for name in (f"20241231-{triple}", f"20250101-r2-{triple}", f"{R3}-{triple}", f"{R3}-{triple}-runtime", ".ffmpeg.stale"):
                (ffmpeg / "releases" / name).mkdir(parents=True)
                (ffmpeg / "releases" / name / "file").write_text(name)
            for name in ("kept-dir", "20241231-other-triple", f"{R3}-{triple}-runtime-extra"):
                (ffmpeg / "releases" / name).mkdir(parents=True)
            (ffmpeg / "releases/loose-file").write_text("x")
            (ffmpeg / "releases/20241231-link").symlink_to(elsewhere)

        def pinned():
            file_at(ffmpeg / "pins/player", f"{R3}\n20250101\n")()
            file_at(ffmpeg / "pins/empty", "")()
            (ffmpeg / "pins/folder").mkdir()
            retired()

        def old_current():
            old = ffmpeg / "releases" / f"20241231-{triple}"
            (old / "bin").mkdir(parents=True)
            (old / "bin/ffmpeg").write_text("old")
            (ffmpeg / "current").symlink_to(old)
            (bin_dir / "ffmpeg").symlink_to(ffmpeg / "current/bin/ffmpeg")
            (bin_dir / "ffprobe").symlink_to(ffmpeg / "current/bin/ffprobe")

        accepted = {
            "retired and foreign releases": retired,
            "pins keep their releases": pinned,
            "migrating from a static release": old_current,
            "dangling current": link_at(ffmpeg / "current", ffmpeg / "releases/vanished"),
            "launchers into a release": link_at(bin_dir / "ffmpeg", ffmpeg / "releases" / f"{R2}-{triple}-runtime/bin/ffmpeg"),
            "unrelated state": file_at(home / ".local/state/dl/ffmpeg", "stale"),
        }
        for name, prepare in accepted.items():
            with self.subTest(accepted=name):
                result = self.compare(["ffmpeg"], [(seed(prepare), 0)])
                self.assertEqual(self.states(result[0]), ["applied"], name)
        kept = self.compare(["ffmpeg"], [(seed(pinned), 0)])[0]["home"]
        self.assertIn(f".local/share/ffmpeg/releases/{R3}-{triple}-runtime/file", kept)
        self.assertIn(".local/share/ffmpeg/releases/kept-dir", kept)
        self.assertNotIn(f".local/share/ffmpeg/releases/{R3}-{triple}", kept)
        self.assertNotIn(f".local/share/ffmpeg/releases/20241231-{triple}", kept)
        self.assertNotIn(".local/share/ffmpeg/releases/.ffmpeg.stale", kept)

    def test_ffmpeg_without_a_usable_release_keeps_the_install_like_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.use(platform)
                def unlisted():
                    self.ffmpeg_release(R2, listed=False, tags=[(R2, "2026-02-02T00:00:00Z"), (R1, "2026-01-02T00:00:00Z")])

                cases = {
                    "no feed": lambda: (self.fixtures.pop(f"https://github.com/{FFMPEG}/releases.atom", None), self.publish()),
                    "empty feed": lambda: self.feed(FFMPEG, []),
                    "no checksums": lambda: self.ffmpeg_release(R2, sums=False, tags=[(R2, "2026-02-02T00:00:00Z")]),
                    "unlisted newest": unlisted,
                }
                for name, prepare in cases.items():
                    with self.subTest(case=name):
                        steps = self.compare(["ffmpeg"], [(lambda: self.ffmpeg_release(), 0), (prepare, 0)])
                        self.assertEqual(steps[1]["home"], steps[0]["home"], name)
                        fresh = self.compare(["ffmpeg"], [(prepare, 1)])
                        self.assertNotIn(".local/bin/ffmpeg", fresh[0]["home"], name)

    def test_ffmpeg_darwin_signatures_are_checked_like_python(self):
        self.use("darwin")
        steps = self.compare(["ffmpeg"], [(lambda: (self.ffmpeg_release(), self.signing.write_text("1")), 1)])
        self.assertIn("code signature check failed for", self.details(steps[0])[0])
        self.signing.unlink()
        steps = self.compare(["ffmpeg"], [(lambda: self.ffmpeg_release(), 0)])
        self.assertTrue(any(line.startswith("codesign --verify --strict") for line in steps[0]["commands"]))


    def player_release(self, tag: str = "v1", *, pin: str | None = f"9.0.2+{R1}", etag: str = '"one"', body: bytes | None = None, extension: str | None = None,
                       sums_digest: str = "", sums: bool = True, status: int = 0, tags: list[tuple[str, str]] | None = None, feed: bool = True,
                       program: bytes | None = None, members: dict[str, Any] | None = None, readme: str | None = None, plist: bytes | None = None) -> str:
        """Serve a Player release: feed, archive and SHA256SUMS. The darwin app declares `pin` in Info.plist and the linux tarball in its README."""
        repository = "joshuarli/play"
        if feed:
            self.feed(repository, tags or [(tag, "2026-01-02T00:00:00Z")])
        script = program or b"#!/bin/sh\nprintf 'player %s\\n' \"$*\" >> \"$HOME/../commands.log\"\nexit 0\n"
        if self.platform == "darwin":
            info = plist if plist is not None else plistlib.dumps({"CFBundleName": "Player", **({} if pin is None else {"PlayerFFmpegRuntime": pin})})
            content = members if members is not None else {"Player.app/Contents/MacOS/player": script, "Player.app/Contents/Info.plist": (info, 0o644)}
            kind = extension or "zip"
            stem, packed = "Player-aarch64-apple-darwin", archived(content, "zip" if kind == "zip" else "tar.xz")
        else:
            text = readme if readme is not None else ("" if pin is None else f"FFmpeg runtime: {pin}\n")
            content = members if members is not None else {"player": script, "README": (text.encode(), 0o644)}
            kind = extension or "tar.gz"
            stem, packed = "player-x86_64-linux-musl", (archived(content) if kind == "tar.xz" else gzipped({name: value[0] if isinstance(value, tuple) else value for name, value in content.items()}))
        packed = body if body is not None else packed
        name = f"{stem}.{kind}"
        base = f"https://github.com/{repository}/releases/download/{tag}"
        if status:
            self.refuse(f"{base}/{name}", status)
        else:
            self.put(f"{base}/{name}", packed, etag=etag)
        if sums:
            self.sums(base, {name: sums_digest or digest(packed)})
        return name

    def player_host(self, platform: str):
        self.use(platform)
        if platform == "linux":
            self._script("bin/ldd", "#!/bin/sh\nprintf 'musl libc (x86_64)\\n' >&2\nexit 1\n")
        else:
            self._script("bin/codesign", f"#!/bin/sh\nprintf 'codesign %s\\n' \"$*\" >> '{self.commands}'\n"
                                         f"case \"$*\" in *Player.app*) [ ! -f '{self.signing}' ] || exit \"$(cat '{self.signing}')\" ;; esac\n"
                                         f"case \"$*\" in *--force*) [ ! -f '{self.root}/sign-fail' ] || exit 1 ;; esac\n")
            self._script("bin/install_name_tool", f"#!/bin/sh\nprintf 'install_name_tool %s\\n' \"$*\" >> '{self.commands}'\n[ ! -f '{self.root}/rpath-fail' ] || exit 1\n")

    def test_player_installs_repeats_and_replaces_like_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.player_installs_repeats_and_replaces_like_python_on(platform)

    def player_installs_repeats_and_replaces_like_python_on(self, platform: str):
        self.player_host(platform)
        home = self.root / "home"
        both = [(R2, "2026-02-02T00:00:00Z"), (R1, "2026-01-02T00:00:00Z")]

        def fresh():
            self.ffmpeg_release()
            self.player_release()

        def newer():
            self.ffmpeg_release(R2, tags=both)
            self.player_release("v2", pin=f"9.0.2+{R2}", tags=[("v2", "2026-03-02T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")], etag='"two"')

        def retagged():
            self.player_release("v2", pin=f"9.0.2+{R2}", tags=[("v2", "2026-03-02T00:00:00Z")], etag='"three"', program=b"#!/bin/sh\nexit 0\n")

        def damaged():
            ((home / "Applications/Player.app/Contents/MacOS/player") if platform == "darwin" else (home / ".local/share/player/current/bin/player")).unlink()

        def forgotten():
            (home / ".local/state/dl/player").unlink()

        steps = self.compare(["player"], [(fresh, 0), (lambda: None, 0), (newer, 0), (retagged, 0), (damaged, 0), (forgotten, 1 if platform == "darwin" else 0)])
        self.assertEqual(steps[0]["stdout"][-1].startswith("✓ Installed"), True)
        self.assertEqual(steps[1]["stdout"][-1], "· player is current (v1)")
        self.assertIn(".local/share/ffmpeg/pins/player", steps[2]["home"])


    @unittest.skipUnless(sys.platform == "linux", "requires Linux set-group-ID inheritance")
    def test_release_directories_keep_the_set_group_id_bit_their_home_passes_down_like_python(self):
        """On an adduser home (2755) every directory ssh, bctl, ffmpeg and player install keeps the inherited bit, so modes and fingerprints match."""
        self.player_host("linux")
        self.setgid_home()

        def fresh():
            self.build(members={**{name: release.program(name, "1.2.3") for name in SSH_COMMANDS}, "share/doc/": (None, 0o700),
                                "share/doc/note": (b"note", 0o644)})
            self.bctl_release()
            self.ffmpeg_release()
            self.player_release()

        home = self.compare(["ssh", "bctl", "ffmpeg", "player"], [(fresh, 0)])[0]["home"]
        released = [name for name in home if name.startswith((".local/share/ssh/", ".local/share/bctl/", ".local/share/ffmpeg/", ".local/share/player/"))
                    and home[name][0] == "dir"]
        self.assertTrue(any(name.endswith("/share/doc") for name in released), released)
        self.assertEqual({name: oct(home[name][1]) for name in released if not home[name][1] & stat.S_ISGID}, {})

    def test_player_refusals_and_kept_installs_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.player_refusals_and_kept_installs_match_python_on(platform)

    def player_refusals_and_kept_installs_match_python_on(self, platform: str):
        self.player_host(platform)
        darwin = platform == "darwin"
        name = "Player-aarch64-apple-darwin.zip" if darwin else "player-x86_64-linux-musl.tar.gz"
        base = "https://github.com/joshuarli/play/releases/download/v1"
        unknown = f"9.0.2+release-{'9' * 40}"

        def served(**options):
            def prepare():
                self.ffmpeg_release()
                self.player_release(**options)
            return prepare

        def broken_runtime(configure):
            def prepare():
                self.ffmpeg_release(configure=configure)
                self.player_release()
            return prepare

        def unavailable():
            self.ffmpeg_release()
            self.player_release()
            self.fixtures[f"{base}/{name}"]["status_unranged"] = 500
            self.publish()

        refusals = {
            "no declaration": (served(pin=None), "does not declare its FFmpeg runtime" if darwin else "README must declare exactly one FFmpeg runtime"),
            "malformed declaration": (served(pin="nine+release-1"), "does not declare its FFmpeg runtime"),
            "declaration without a plus": (served(pin="9.0.2"), "does not declare its FFmpeg runtime"),
            "declaration without version": (served(pin=f"+{R1}"), "does not declare its FFmpeg runtime"),
            "two pluses": (served(pin=f"9.0.2+{R1}+x"), "does not declare its FFmpeg runtime"),
            "dated runtime": (served(pin="9.0.2+20250101"), "SHA256SUMS is unavailable in 20250101"),
            "runtime not published": (served(pin=unknown), "runtime archive is not listed in"),
            "bad digest": (served(sums_digest="1" * 64), f"{name} checksum mismatch"),
            "no checksums": (served(sums=False), "SHA256SUMS download failed"),
            "download": (unavailable, f"{name} download failed"),
            "unusable tag": (served(tag="-v1", tags=[("-v1", "2026-01-02T00:00:00Z")]), "is not a usable release tag"),
            "program fails": (served(program=b"#!/bin/sh\necho 'no display' >&2\nexit 3\n"), "the release does not run: no display"),
            "silent program failure": (served(program=b"#!/bin/sh\nexit 4\n"), "the release does not run: 4"),
            "runtime with a bad library": (broken_runtime(lambda spec: spec.omit.add("libswscale")), "libswscale"),
        }
        if darwin:
            refusals |= {
                "not an archive": (served(body=b"not a zip", sums_digest=digest(b"not a zip")), "release archive is invalid"),
                "no executable": (served(members={"Player.app/Contents/Info.plist": (plistlib.dumps({}), 0o644)}), "release archive is invalid"),
                "no plist": (served(members={"Player.app/Contents/MacOS/player": b"#!/bin/sh\n"}), "Info.plist is unreadable"),
                "unquoted plist": (served(plist=b"not xml"), "Info.plist is unreadable"),
                "runtime not a string": (served(plist=plistlib.dumps({"PlayerFFmpegRuntime": 3})), "does not declare its FFmpeg runtime"),
                "nested declaration": (served(plist=plistlib.dumps({"Other": {"PlayerFFmpegRuntime": f"9.0.2+{R1}"}})), "does not declare its FFmpeg runtime"),
                "signature": (lambda: (served()(), self.signing.write_text("1")), "signature verification failed"),
                "resigning": (lambda: (served()(), (self.root / "sign-fail").write_text("")), "signing the app with the FFmpeg runtime path failed"),
                "rpath": (lambda: (served()(), (self.root / "rpath-fail").write_text("")), "could not add the FFmpeg runtime to the app's library path"),
                "app is a link": (lambda: (served()(), (self.root / "home/Applications").mkdir(), (self.root / "home/Applications/Player.app").symlink_to(self.root)),
                                  "is not managed by dl"),
                "app without a record": (lambda: (served()(), (self.root / "home/Applications/Player.app").mkdir(parents=True)), "is not managed by dl"),
                "foreign launcher": (lambda: (served()(), (self.root / "home/.local/bin").mkdir(parents=True), (self.root / "home/.local/bin/player").write_text("x")),
                                     "is not managed by dl"),
            }
        else:
            refusals |= {
                "no player": (served(members={"README": (f"FFmpeg runtime: 9.0.2+{R1}\n".encode(), 0o644)}), "must contain exactly one player binary and one README"),
                "no README": (served(members={"player": b"#!/bin/sh\n"}), "must contain exactly one player binary and one README"),
                "empty player": (served(members={"player": b"", "README": (f"FFmpeg runtime: 9.0.2+{R1}\n".encode(), 0o644)}), "could not extract player"),
                "two declarations": (served(readme=f"FFmpeg runtime: 9.0.2+{R1}\nFFmpeg runtime: 9.0.2+{R1}\n"), "README must declare exactly one FFmpeg runtime"),
                "indented declaration": (served(readme=f" FFmpeg runtime: 9.0.2+{R1}\n"), "README must declare exactly one FFmpeg runtime"),
                "declaration with a space": (served(readme="FFmpeg runtime: 9.0.2 +x\n"), "README must declare exactly one FFmpeg runtime"),
                "carriage return": (served(readme=f"FFmpeg runtime: 9.0.2+{R1}\r\n"), "README must declare exactly one FFmpeg runtime"),
                "launcher is foreign": (lambda: (served()(), (self.root / "home/.local/bin").mkdir(parents=True), (self.root / "home/.local/bin/player").symlink_to(self.root)),
                                        "is not managed by dl"),
                "current is a directory": (lambda: (served()(), (self.root / "home/.local/share/player/current").mkdir(parents=True)), "is not a dl-managed symlink"),
                "releases is a file": (lambda: (served()(), (self.root / "home/.local/share/player").mkdir(parents=True),
                                                (self.root / "home/.local/share/player/releases").write_text("x")), "is not a directory"),
            }
        for label, (prepare, fragment) in refusals.items():
            with self.subTest(refusal=label):
                refused = self.compare(["player"], [(prepare, 1)])
                self.assertIn("failed", self.states(refused[0]), label)
                self.assertIn(fragment, "\n".join(self.details(refused[0])), label)


    def test_player_kept_installs_failed_upgrades_and_hosts_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.player_kept_installs_failed_upgrades_and_hosts_match_python_on(platform)

    def player_kept_installs_failed_upgrades_and_hosts_match_python_on(self, platform: str):
        self.player_host(platform)
        home = self.root / "home"
        both = [(R2, "2026-02-02T00:00:00Z"), (R1, "2026-01-02T00:00:00Z")]
        pin = home / ".local/share/ffmpeg/pins/player"

        def fresh():
            self.ffmpeg_release()
            self.player_release()

        cases = {
            "no feed": lambda: (self.fixtures.pop("https://github.com/joshuarli/play/releases.atom", None), self.publish()),
            "empty feed": lambda: self.feed("joshuarli/play", []),
            "no archive": lambda: self.player_release("v2", status=404, tags=[("v2", "2026-03-02T00:00:00Z")]),
        }
        for label, prepare in cases.items():
            with self.subTest(kept=label):
                steps = self.compare(["player"], [(fresh, 0), (prepare, 0)])
                self.assertEqual(steps[1]["home"], steps[0]["home"], label)
                self.assertIn("! Warning: keeping installed player (", "\n".join(steps[1]["stderr"]), label)
                self.assertIn("will retry next run", "\n".join(steps[1]["stderr"]), label)

        def failing_upgrade():
            self.ffmpeg_release(R2, tags=both)
            self.player_release("v2", pin=f"9.0.2+{R2}", tags=[("v2", "2026-03-02T00:00:00Z"), ("v1", "2026-01-02T00:00:00Z")], etag='"two"',
                                program=b"#!/bin/sh\nexit 5\n")

        steps = self.compare(["player"], [(fresh, 0), (failing_upgrade, 1)])
        self.assertIn("the release does not run", self.details(steps[1])[-1])
        self.assertEqual(steps[1]["home"][".local/share/ffmpeg/pins/player"][2], steps[0]["home"][".local/share/ffmpeg/pins/player"][2])
        assert pin

        def pinned_before():
            self.ffmpeg_release()
            self.player_release(program=b"#!/bin/sh\nexit 6\n")
            pin.parent.mkdir(parents=True)
            pin.write_text(f"{R1}\n")

        restored = self.compare(["player"], [(pinned_before, 1)])
        self.assertEqual(restored[0]["home"][".local/share/ffmpeg/pins/player"][0], "file")

        def stray_releases():
            fresh()
            (home / ".local/share/ffmpeg/pins").mkdir(parents=True)
            (home / ".local/share/ffmpeg/pins/other").write_text(f"{R3}\n")

        self.compare(["player"], [(stray_releases, 0)])

        glibc = "#!/bin/sh\nprintf 'ldd (GNU libc) 2.35\\n'\n"

        def gnu():
            fresh()
            self._script("bin/ldd", glibc)

        if platform == "linux":
            refused = self.compare(["player"], [(gnu, 1)])
            self.assertIn("Player is musl-only and this host's userland is glibc", "\n".join(self.details(refused[0])))

    def test_player_installs_from_the_other_archive_formats_like_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.player_host(platform)
                for extension in (("tar.xz", "zip") if platform == "darwin" else ("tar.xz", "tar.gz")):
                    with self.subTest(extension=extension):
                        def fresh(extension=extension):
                            self.ffmpeg_release()
                            self.player_release(extension=extension)

                        steps = self.compare(["player"], [(fresh, 0)])
                        self.assertEqual(self.states(steps[0]), ["applied", "applied"])

    def test_player_binary_plists_and_layout_conflicts_match_python(self):
        self.player_host("darwin")
        home = self.root / "home"
        def binary():
            self.ffmpeg_release()
            self.player_release(plist=plistlib.dumps({"PlayerFFmpegRuntime": f"9.0.2+{R1}"}, fmt=plistlib.FMT_BINARY))

        self.compare(["player"], [(binary, 0)])
        for label, document in {"integer": {"PlayerFFmpegRuntime": 3}, "other keys": {"A": "x", "PlayerFFmpegRuntime": f"9.0.2+{R1}", "Z": [1, "y"]},
                                "no key": {"A": "x"}, "unicode": {"PlayerFFmpegRuntime": "9.0.2+\u00e9"}, "long": {f"k{n}": "v" * n for n in range(40)}}.items():
            with self.subTest(binary=label):
                def prepared(document=document):
                    self.ffmpeg_release()
                    self.player_release(plist=plistlib.dumps(document, fmt=plistlib.FMT_BINARY))

                self.compare(["player"], [(prepared, 0 if label in ("other keys",) else 1)])

        def managed_launcher():
            binary()
            (home / ".local/bin").mkdir(parents=True)
            (home / ".local/bin/player").symlink_to(home / "Applications/Player.app/Contents/MacOS/player")

        self.compare(["player"], [(managed_launcher, 0)])

        def retired_app():
            managed_launcher()
            (home / "Applications/Player.app/Contents/MacOS").mkdir(parents=True)
            (home / "Applications/Player.app/Contents/MacOS/player").write_text("old")
            (home / ".local/state/dl").mkdir(parents=True)
            (home / ".local/state/dl/player").write_text("old\n")

        steps = self.compare(["player"], [(retired_app, 0)])
        self.assertEqual(self.states(steps[0]), ["applied", "applied"])
        self.compare(["player"], [(lambda: (binary(), (home / "Applications").mkdir(), (home / "Applications/Player.app").write_text("x"),
                                            (home / ".local/state/dl").mkdir(parents=True), (home / ".local/state/dl/player").write_text("old\n")), 1)])

    def test_player_linux_layout_conflicts_match_python(self):
        self.player_host("linux")
        home = self.root / "home"
        share = home / ".local/share/player"

        def seeded(prepare):
            def prepared():
                self.ffmpeg_release()
                self.player_release()
                prepare()
            return prepared

        def legacy_launcher():
            (home / ".local/bin").mkdir(parents=True)
            (home / ".local/bin/player").write_text("#!/bin/sh\n")
            (home / ".local/bin/player").chmod(0o755)
            (home / ".local/state/dl").mkdir(parents=True)
            (home / ".local/state/dl/player").write_text("old\n")

        def old_releases():
            (share / "releases/old").mkdir(parents=True)
            (share / "releases/old/file").write_text("x")
            (share / "releases/.hidden").mkdir()
            (share / "releases/loose").write_text("x")

        def dangling_current():
            share.mkdir(parents=True)
            (share / "current").symlink_to(share / "releases/vanished")

        for label, prepare in {"legacy launcher": legacy_launcher, "old releases": old_releases, "dangling current": dangling_current}.items():
            with self.subTest(accepted=label):
                steps = self.compare(["player"], [(seeded(prepare), 0)])
                self.assertEqual(self.states(steps[0]), ["applied", "applied"], label)
        before = self.compare(["player"], [(seeded(old_releases), 0)])[0]["home"]
        self.assertNotIn(".local/share/player/releases/old", before)
        self.assertIn(".local/share/player/releases/loose", before)


    def test_player_has_no_release_for_linux_aarch64_like_python(self):
        triple = "aarch64-unknown-linux-musl"
        self.host("Linux", "aarch64")
        self.platform, self.arch, self.triple = "linux", "aarch64", triple
        self._script("bin/ldd", "#!/bin/sh\nprintf 'musl libc (aarch64)\\n' >&2\nexit 1\n")

        def served():
            self.ffmpeg_release()
            self.player_release()

        with mock.patch.dict(TRIPLES, {"linux": triple}):
            refused = self.compare(["player"], [(served, 1)])
        self.assertIn("no Player release for linux/aarch64", "\n".join(self.details(refused[0])))


    def test_player_installs_a_dated_runtime_like_python(self):
        dated = "20250101"
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.player_host(platform)
                triple = self.triple
                asset = f"ffmpeg-9.0.2+{dated}-{triple}-runtime.tar.gz"

                def served(**options):
                    def prepare():
                        self.ffmpeg_release()
                        self.ffmpeg_release(dated, feed=False, **options)
                        self.player_release(pin=f"9.0.2+{dated}")
                    return prepare

                installed = self.compare(["player"], [(served(), 0), (lambda: None, 0)])
                self.assertIn(f".local/share/ffmpeg/releases/{dated}-{triple}-runtime/bin/ffmpeg", installed[0]["home"])
                self.assertEqual(installed[0]["home"][".local/share/ffmpeg/pins/player"][2], digest(f"{dated}\n".encode()))
                refusals = {
                    "bad digest": (served(sums_digest="1" * 64), f"{asset} checksum mismatch"),
                    "unlisted": (served(listed=False), "runtime archive is not listed in"),
                    "listed twice": (served(extra_sums={f"ffmpeg-9.0.2+{dated}-other-{triple}-runtime.tar.gz": "0" * 64}), "runtime archive is not listed in"),
                    "other version": (served(version="9.0.1"), "runtime archive is not listed in"),
                    "no checksums": (served(sums=False), "SHA256SUMS is unavailable in"),
                    "download": (served(status=500), f"{asset} download failed"),
                }
                for label, (prepare_refusal, fragment) in refusals.items():
                    with self.subTest(refusal=label):
                        refused = self.compare(["player"], [(prepare_refusal, 1)])
                        self.assertIn(fragment, "\n".join(self.details(refused[0])), label)


def load_tests(loader, standard_tests, pattern):
    """Run only this module's tests, not the inherited integration and release tests."""
    names = [name for name in vars(XshArchiveToolsTests) if name.startswith("test_")]
    return unittest.TestSuite(loader.loadTestsFromName(name, XshArchiveToolsTests) for name in names)


if __name__ == "__main__":
    unittest.main()
