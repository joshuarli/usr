"""Compare Python sync's archive-bundle installers with the XSH executor over served GitHub releases and fake commands."""

from __future__ import annotations

import hashlib
import io
import json
import re
import stat
import sys
import tarfile
import unittest
import zipfile
from pathlib import Path
from typing import Any

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import test_xsh_tools_release as release  # noqa: E402

SHA = "a" * 40
OTHER = "b" * 40
SSH_COMMANDS = ["ssh", "ssh-keygen", "ssh-agent", "ssh-add", "sftp", "scp"]
OXISH_COMMANDS = ["oxish-server", "oxish-session"]
BUILD = "laputa-systems/ssh-build"


def digest(body: bytes) -> str:
    return hashlib.sha256(body).hexdigest()


def archived(members: dict[str, Any], extension: str = "tar.xz") -> bytes:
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
            bundle.addfile(info, io.BytesIO(data) if info.size else None)
    return buffer.getvalue()


class XshArchiveToolsTests(release.XshReleaseToolsTests):
    """`sync tools` for archive-bundle tools, compared with the Python executor over a served fixture."""

    def normalize(self, text: str) -> str:
        text = re.sub(r"(/releases/\.)(?:ssh|oxish|bctl|tmp)\w*", r"\1<stage>", text)
        text = re.sub(r"(/\.local/bin/)\.([\w-]+)\.\w{6,}(?:\.tmp)?", r"\1.\2.<stage>", text)
        return re.sub(r"-D \S+", "-D <tmp>", text)

    def snapshot(self) -> dict[str, tuple[Any, ...]]:
        found = super().snapshot()
        home = self.root / "home"
        for path in sorted(home.rglob("*")):
            if path.is_dir() and not path.is_symlink():
                found[self.normalize(str(path.relative_to(home)))] = ("dir", stat.S_IMODE(path.stat().st_mode))
        return found

    def compare(self, tools: list[str], steps) -> list[dict[str, Any]]:
        """Run the steps under each executor and name every observation that differs, with only the differing entries."""
        outcomes = [self.trace(executor, tools, steps) for executor in ("python", "xsh")]
        for index, (python, xsh) in enumerate(zip(*outcomes)):
            differences = []
            for key in python:
                if python[key] == xsh[key]:
                    continue
                if isinstance(python[key], dict):
                    differences += [f"{key}[{name}]: python {python[key].get(name)!r} xsh {xsh[key].get(name)!r}"
                                    for name in sorted(set(python[key]) | set(xsh[key])) if python[key].get(name) != xsh[key].get(name)]
                else:
                    differences.append(f"{key}: python {python[key]!r} xsh {xsh[key]!r}")
            self.assertEqual(differences, [], f"step {index}")
        return outcomes[0]

    def build(self, product: str = "ssh", *, tag: str = f"release-{SHA}", version: str = "1.2.3", etag: str = '"one"',
              members: dict[str, bytes] | None = None, extension: str = "tar.xz", listed: bool = True, sums_digest: str = "",
              manifest: dict[str, Any] | bytes | None = None, feed: bool = True, tags: list[tuple[str, str]] | None = None,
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
        known = dict(reversed(line.split("  ", 1)) for line in Path(served["path"]).read_text().splitlines()) if served else {}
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
        self.assertEqual(home[f"{data}/ssh/releases/release-{SHA}-{self.triple}"], ("dir", 0o700))
        self.assertEqual(home[f"{data}/ssh/releases/release-{SHA}-{self.triple}/ssh"], ("file", 0o755, digest(release.program("ssh", "1.2.3"))))
        self.assertEqual(home[".local/state/dl/ssh"], ("file", 0o644, digest(b'"one"\n')))
        self.assertIn(f"✓ Installed {self.root}/home/.local/bin/ssh", steps[0]["stdout"])
        self.assertIn(f"↓ Downloading ssh-1.2.3-{self.triple}.tar.xz ...", steps[0]["stdout"])
        self.assertEqual(steps[1]["home"], home)
        self.assertIn(f"· ssh is current (release-{SHA})", steps[1]["stdout"])
        self.assertEqual([line for line in steps[1]["stdout"] if line.startswith(("✓", "↓"))], [])
        self.assertEqual(steps[2]["home"][f"{data}/ssh/current"], ("link", f"{self.root}/home/{data}/ssh/releases/{second}-{self.triple}"))
        self.assertIn(f"{data}/ssh/releases/release-{SHA}-{self.triple}", steps[2]["home"])
        self.assertEqual(steps[3]["home"][".local/state/dl/ssh"], ("file", 0o644, digest(b'"three"\n')))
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
                self.assertEqual(home[".local/state/dl/oxish-server"], ("file", 0o644, digest(b'"one"\n')))
                self.assertIn(f"✓ Installed {self.root}/home/.local/bin/oxish-server", steps[0]["stdout"])
                self.assertIn(f"· oxish is current (release-{SHA})", steps[1]["stdout"])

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


def load_tests(loader, standard_tests, pattern):
    """Run only this module's tests, not the inherited integration and release tests."""
    names = [name for name in vars(XshArchiveToolsTests) if name.startswith("test_")]
    return unittest.TestSuite(loader.loadTestsFromName(name, XshArchiveToolsTests) for name in names)


if __name__ == "__main__":
    unittest.main()
