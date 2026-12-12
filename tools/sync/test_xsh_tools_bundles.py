"""Compare the XSH release-bundle installers (zig, node-build, uv) with Python sync on served fixtures, offline."""

from __future__ import annotations

import hashlib
import io
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tarfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from typing import Any, Callable, Literal
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_integration as base  # noqa: E402
import xsh_prepared  # noqa: E402
from test_xsh_uninstall import corruptions  # noqa: E402

TAG = "release-" + "c" * 40
OTHER_TAG = "release-" + "d" * 40
STAGE = re.compile(r"\.(?:node-build|zig|uvx?)\.[A-Za-z0-9_]+|\.tmp[A-Za-z0-9_]+")
TRANSPORT = re.compile(r"HTTP Error (\d+): fixture status|HTTP status (\d+)")
NOISE = re.compile(r"^(sh: |xattr: |.*replacing existing signature)")
RECORDED_TRIPLE = "aarch64-apple-darwin"
WATCHED = (".local/bin", ".local/share/zig", ".local/share/node-build", ".local/state/dl")
WATCHED_BELOW = tuple(f"{name}/" for name in WATCHED)
OWNED = ".local/state/sync/dl-owned"
SKIPPED = (".local/share/buildlib/cache",)
HELP_LINE = "Maintained by Joshua Li: https://github.com/laputa-systems/zig-build"
ZIG = f"""#!/bin/sh
case "$1" in
version) echo 0.17.1 ;;
--help) echo "usage: zig"; echo "{HELP_LINE}" ;;
run) [ -f "$2" ] && printf zig-smoke-ok ;;
*) exit 2 ;;
esac
""".encode()
BAD_MACHO = struct.pack("<IiiIIIII", 0xFEEDFACF, 0x0100000C, 0, 2, 1, 4096, 0, 0) + b"\x01\x00\x00\x00\xff\xff\xff\xff" + b"x" * 100
NODE = b"#!/bin/sh\necho v20.0.0\n"
UV = b"#!/bin/sh\necho uv 0.9.0\n"


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def entry(name: str, data: bytes = b"", mode: int = 0o644, kind: str = "file", link: str = "") -> dict[str, Any]:
    return {"name": name, "data": data, "mode": mode, "kind": kind, "link": link}


def tar_bytes(members: list[dict[str, Any]], mode: Literal["w:xz", "w:gz"] = "w:xz") -> bytes:
    stream = io.BytesIO()
    archive = tarfile.open(fileobj=stream, mode="w:xz") if mode == "w:xz" else tarfile.open(fileobj=stream, mode="w:gz")
    with archive as bundle:
        for item in members:
            info = tarfile.TarInfo(item["name"])
            info.mode = item["mode"]
            if item["kind"] == "dir":
                info.type = tarfile.DIRTYPE
                bundle.addfile(info)
            elif item["kind"] in ("symlink", "hardlink"):
                info.type = tarfile.SYMTYPE if item["kind"] == "symlink" else tarfile.LNKTYPE
                info.linkname = item["link"]
                bundle.addfile(info)
            else:
                info.size = len(item["data"])
                bundle.addfile(info, io.BytesIO(item["data"]))
    return stream.getvalue()


def atom(repository: str, tags: list[str]) -> bytes:
    entries = "".join(
        f'<entry><updated>2026-01-{10 + index:02d}T00:00:00Z</updated>'
        f'<link rel="alternate" href="https://github.com/{repository}/releases/tag/{tag}"/></entry>'
        for index, tag in enumerate(tags))
    return f"<feed>{entries}</feed>".encode()


class XshToolsBundlesTests(base.XshToolsIntegrationTests):
    """`sync tools` for zig, node-build and uv through the public launcher, checked against the recorded fixtures in `tools/sync/fixtures/test_xsh_tools_bundles`."""

    maxDiff = None
    native_tests = {
        "test_probe_reads_a_bounded_body_and_falls_back_to_head_past_it",
        "test_unrecorded_host_skips_replay",
        "test_uv_partial_install_with_unusable_second_member",
        "test_uv_refuses_a_bad_gzip_trailer_despite_matching_release_digest",
    }

    def setUp(self):
        super().setUp()
        if self.triple != RECORDED_TRIPLE and self.id().rsplit(".", 1)[-1] not in self.native_tests:
            self.skipTest(f"needs a Linux recording of the Python executor for {self.triple}")
        self.fixture = xsh_prepared.Fixture(self, self.root)
        self.urls: dict[str, dict[str, Any]] = {}
        self.served = self.root / "served"
        self.served.mkdir()
        self.env["SYNC_VERBOSE"] = self.xsh_env["SYNC_VERBOSE"] = "1"
        self.publish()

    def publish(self):
        fixtures = self.root / "urls.json"
        fixtures.write_text(json.dumps(self.urls))
        self.env["SYNC_XSH_OFFLINE_URLS"] = self.xsh_env["SYNC_XSH_OFFLINE_URLS"] = str(fixtures)

    def put(self, url: str, data: bytes, headers: dict[str, str] | None = None) -> None:
        location = self.served / f"{len(self.urls)}-{digest(url.encode())[:12]}"
        location.write_bytes(data)
        self.urls[url] = {"path": str(location), **({"headers": headers} if headers else {})}
        self.publish()

    def refuse(self, url: str, status: int = 404) -> None:
        self.urls[url] = {"status": status}
        self.publish()

    def forget(self, url: str) -> None:
        self.urls.pop(url, None)
        self.publish()

    def release(self, repository: str, product: str, version: str, archive: bytes, *, tag: str = TAG,
                manifest: dict[str, Any] | None = None, listed: str | None = None, served: bytes | None = None) -> SimpleNamespace:
        name = f"{product}-{version}-{self.triple}.tar.xz"
        manifest_name = f"{product}-{version}-{self.triple}.manifest.json"
        document = {"schema_version": 1, "product": product, "version": version, "target": self.triple,
                    "source_revision": tag[len("release-"):]}
        manifest_bytes = json.dumps(manifest if manifest is not None else document).encode()
        base_url = f"https://github.com/{repository}/releases/download/{tag}"
        sums = f"{listed or digest(archive)}  {name}\n{digest(manifest_bytes)}  {manifest_name}\n".encode()
        release = SimpleNamespace(tag=tag, name=name, base=base_url, archive=archive, sha256=digest(archive), size=len(archive),
                                  manifest_name=manifest_name, repository=repository, version=version)
        self.put(f"{base_url}/SHA256SUMS", sums)
        self.put(f"{base_url}/{manifest_name}", manifest_bytes)
        self.put(f"{base_url}/{name}", archive if served is None else served)
        return release

    def pin_zig(self, release: SimpleNamespace, *, sha256: str | None = None, size: int | None = None, tag: str | None = None,
                name: str | None = None) -> None:
        document = json.loads(self.lock.read_text())
        document["tools"]["zig"] = {
            "repository": "laputa-systems/zig-build", "tag": tag or release.tag, "product": "zig", "version": "0.17.1",
            "assets": {self.triple: {"name": name or release.name, "size": size or release.size,
                                     "sha256": sha256 or release.sha256}}}
        self.lock.write_text(json.dumps(document))

    def zig_identity(self, script: bytes = ZIG) -> dict[str, Any]:
        return {"schema_version": 1, "upstream": {"version": "0.17.1", "revision": "u" * 40},
                "downstream": {"dirty": False, "revision": "d" * 40},
                "llvm": {"repository": "laputa-systems/llvm-prebuilt-musl", "source_revision": "l" * 40, "release_tag": None},
                "compiler_sha256": digest(script)}

    def zig_members(self, *, script: bytes = ZIG, identity: Any = None, lib: bool = True, bin_mode: int = 0o755,
                    top: str | None = None, extra: list[dict[str, Any]] | None = None) -> list[dict[str, Any]]:
        top = top or f"zig-0.17.1-{self.triple}"
        document = self.zig_identity(script) if identity is None else identity
        body = document if isinstance(document, bytes) else json.dumps(document).encode()
        members = [entry(f"{top}/bin/zig", script, bin_mode), entry(f"{top}/share/zig-build/identity.json", body)]
        if lib:
            members.append(entry(f"{top}/lib/zig/std.zig", b"// std\n"))
        return members + (extra or [])

    def zig(self, members: list[dict[str, Any]] | None = None, **options: Any) -> SimpleNamespace:
        archive = tar_bytes(self.zig_members() if members is None else members)
        release = self.release("laputa-systems/zig-build", "zig", "0.17.1", archive, **options)
        self.pin_zig(release)
        return release

    def node_feed(self, tags: list[str]) -> None:
        self.put("https://github.com/laputa-systems/node-build/releases.atom", atom("laputa-systems/node-build", tags))

    def node(self, members: list[dict[str, Any]] | None = None, *, tag: str = TAG, **options: Any) -> SimpleNamespace:
        archive = tar_bytes([entry("node/bin/node", NODE, 0o755), entry("node/LICENSE", b"license\n")]
                            if members is None else members)
        release = self.release("laputa-systems/node-build", "node", "20.1.0", archive, tag=tag, **options)
        self.node_feed([tag])
        return release

    def uv_target(self) -> str:
        arch = self.triple.split("-")[0]
        return f"{arch}-apple-darwin" if "darwin" in self.triple else f"{arch}-unknown-linux-musl"

    def uv(self, members: list[dict[str, Any]] | None = None, *, tag: str = "0.9.0", etag: str | None = '"abc123"',
           sums: str | None = None, served: bytes | None = None) -> SimpleNamespace:
        asset = f"uv-{self.uv_target()}"
        archive = tar_bytes([entry(f"{asset}/uv", UV, 0o755), entry(f"{asset}/uvx", UV, 0o755)]
                            if members is None else members, "w:gz")
        url = f"https://github.com/astral-sh/uv/releases/download/{tag}/{asset}.tar.gz"
        self.put("https://github.com/astral-sh/uv/releases.atom", atom("astral-sh/uv", [tag]))
        self.put(url, archive if served is None else served, {"ETag": etag} if etag else None)
        self.put(url + ".sha256", (sums if sums is not None else f"{digest(archive)}  {asset}.tar.gz\n").encode())
        return SimpleNamespace(tag=tag, url=url, archive=archive, asset=asset)

    def mask(self, text: str) -> str:
        return TRANSPORT.sub("HTTP <status>", STAGE.sub("<stage>", text))

    def listing(self) -> dict[str, str]:
        return xsh_prepared.tree(self.root / "home", self.root, SKIPPED)

    def tree(self, listing: dict[str, str]) -> dict[str, str]:
        return {self.mask(name): entry for name, entry in listing.items() if name in WATCHED or name.startswith(WATCHED_BELOW)}

    def ownership(self, listing: dict[str, str]) -> Any:
        owned = self.root / "home" / OWNED
        return (sorted(self.mask(line) for line in owned.read_text().splitlines()) if owned.exists() else None,
                listing.get(OWNED + ".verified.json"))

    def run_tool(self, executor: str, tool: str, status: int = 0) -> dict[str, Any]:
        result = self.sync_with(executor, "tools", tool, "--json", status=status)
        lines = result.stdout.splitlines()
        listing = self.listing()
        return {"report": json.loads(self.mask(lines[-1]))["tasks"], "stdout": [self.mask(line) for line in lines[:-1]],
                "stderr": [self.mask(line) for line in result.stderr.splitlines() if not NOISE.match(line)],
                "tree": self.tree(listing), "owned": self.ownership(listing)}

    def parity(self, steps: Callable[[str], Any], prepare: Callable[[], object] | None = None) -> Any:
        self.reset_home()
        if prepare is not None:
            prepare()
        outcome = steps(self.fixture.executor)
        self.fixture.check(outcome)
        return outcome

    def single(self, tool: str, status: int, *, prepare: Callable[[], object] | None = None) -> dict[str, Any]:
        return self.parity(lambda executor: self.run_tool(executor, tool, status), prepare)

    def detail(self, outcome: dict[str, Any]) -> str:
        detail = outcome["report"][0]["detail"]
        assert isinstance(detail, str)
        return detail

    def home(self, *parts: str) -> Path:
        return self.root.joinpath("home", *parts)

    def require_triple(self, *triples: str) -> None:
        if self.triple not in triples:
            self.skipTest(f"no release for {self.triple}")

    def test_zig_install_cached_reuse_and_unverified_refusal_match_python(self):
        self.zig()
        release_dir = f".local/share/zig/releases/{TAG}-{self.triple}"

        def steps(executor: str) -> list[Any]:
            fresh = self.run_tool(executor, "zig")
            repeat = self.run_tool(executor, "zig")
            for relative in (".local/bin/zig", ".local/share/zig/current", ".local/state/dl/zig"):
                self.home(relative).unlink()
            reused = self.run_tool(executor, "zig")
            for relative in (".local/bin/zig", ".local/share/zig/current", ".local/state/dl/zig"):
                self.home(relative).unlink()
            self.home(release_dir, "lib/extra").write_text("tampered\n")
            refused = self.run_tool(executor, "zig", 1)
            return [fresh, repeat, reused, refused]

        fresh, repeat, reused, refused = self.parity(steps)
        self.assertEqual([item["report"][0]["state"] for item in (fresh, repeat, reused, refused)],
                         ["applied", "applied", "applied", "failed"])
        self.assertEqual(repeat["stdout"], [f"· zig is current ({TAG})"])
        self.assertIn(f"✓ Installed {self.home('.local/bin/zig')} ({TAG})", fresh["stdout"])
        self.assertIn(f"✓ Installed {self.home('.local/bin/zig')} ({TAG})", reused["stdout"])
        self.assertEqual(sum(line.startswith("↓") for line in reused["stdout"]), 0)
        self.assertIn("is not a verified cached release", self.detail(refused))
        self.assertEqual(self.home(".local/share/zig/current").exists(), False)
        receipt = json.loads(self.home(".local/share/zig/releases", f".{TAG}-{self.triple}.json").read_text())
        self.assertEqual(sorted(receipt), ["fingerprint", "sha256"])

    def test_zig_reuse_reselects_a_stale_state_or_current_link_like_python(self):
        self.zig()
        releases = self.home(".local/share/zig/releases")

        def stale_state() -> None:
            self.home(".local/state/dl/zig").write_text("stale\n")

        def foreign_current() -> None:
            (releases / "other").mkdir()
            self.home(".local/share/zig/current").unlink()
            self.home(".local/share/zig/current").symlink_to(releases / "other")

        for mutate in (stale_state, foreign_current):
            def steps(executor: str, mutate: Callable[[], None] = mutate) -> dict[str, Any]:
                self.run_tool(executor, "zig")
                mutate()
                return self.run_tool(executor, "zig")

            outcome = self.parity(steps)
            self.assertEqual(outcome["stdout"], [f"✓ Installed {self.home('.local/bin/zig')} ({TAG})"])
            self.assertEqual(os.readlink(self.home(".local/share/zig/current")), str(releases / f"{TAG}-{self.triple}"))

    def test_zig_reinstall_over_current_links_writes_a_fresh_receipt_like_python(self):
        self.zig()
        release_dir = self.home(f".local/share/zig/releases/{TAG}-{self.triple}")
        receipt = self.home(f".local/share/zig/releases/.{TAG}-{self.triple}.json")

        def steps(executor: str) -> dict[str, Any]:
            self.run_tool(executor, "zig")
            shutil.rmtree(release_dir)
            receipt.unlink()
            return self.run_tool(executor, "zig")

        outcome = self.parity(steps)
        self.assertEqual(outcome["stdout"][-1], f"✓ Installed {self.home('.local/bin/zig')} ({TAG})")
        self.assertTrue(receipt.exists())

    def test_zig_state_record_matches_python_metadata(self):
        identity = self.zig_identity()
        identity["llvm"]["release_tag"] = "llvm-tag"
        identity["upstream"]["revision"] = 'résumé "q" \\ ☃ \U0001f600 \U00010400 \U0010fffe \t'
        self.zig(self.zig_members(identity=identity))
        outcome = self.single("zig", 0)
        state = json.loads(self.home(".local/state/dl/zig").read_text())
        self.assertEqual(state["upstream_revision"], identity["upstream"]["revision"])
        self.assertEqual(state["llvm_release_tag"], "llvm-tag")
        self.assertEqual(outcome["report"][0]["state"], "applied")

    def test_zig_cached_reuse_requires_the_ownership_proof_like_python(self):
        self.zig()
        release_dir = self.home(f".local/share/zig/releases/{TAG}-{self.triple}")
        receipt = self.home(f".local/share/zig/releases/.{TAG}-{self.triple}.json")
        manifest = self.home(".local/state/sync/dl-owned.verified.json")

        def unlink_links():
            for relative in (".local/bin/zig", ".local/share/zig/current", ".local/state/dl/zig"):
                self.home(relative).unlink()

        def forget_receipt_proof():
            document = json.loads(manifest.read_text())
            del document["entries"][str(receipt)]
            manifest.write_text(json.dumps(document))

        def corrupt_manifest():
            manifest.write_text("{")

        def drop_manifest():
            manifest.unlink()

        def wrong_receipt_digest():
            receipt.write_text(json.dumps({"sha256": "0" * 64, "fingerprint": json.loads(receipt.read_text())["fingerprint"]}))

        def broken_receipt():
            receipt.write_text("not json")

        def receipt_symlink():
            data = receipt.read_text()
            (self.root / "elsewhere.json").write_text(data)
            receipt.unlink()
            receipt.symlink_to(self.root / "elsewhere.json")

        def release_symlink():
            moved = release_dir.with_name("moved")
            release_dir.rename(moved)
            release_dir.symlink_to(moved)

        def edit_entry(path: Path, change: Callable[[dict[str, Any]], None]) -> Callable[[], None]:
            def mutate() -> None:
                document = json.loads(manifest.read_text())
                change(document["entries"][str(path)])
                manifest.write_text(json.dumps(document))

            return mutate

        def forget_bundle_proof():
            document = json.loads(manifest.read_text())
            del document["entries"][str(release_dir)]
            manifest.write_text(json.dumps(document))

        def receipt_with(change: Callable[[dict[str, Any]], None]) -> Callable[[], None]:
            def mutate() -> None:
                document = json.loads(receipt.read_text())
                change(document)
                receipt.write_text(json.dumps(document))
                drop_manifest()

            return mutate

        def unproved_symlinked_receipt():
            receipt_symlink()
            drop_manifest()

        def unproved_symlinked_release():
            release_symlink()
            drop_manifest()

        def release_file_with(change: Callable[[dict[str, Any]], None]) -> Callable[[], None]:
            def mutate() -> None:
                shutil.rmtree(release_dir)
                release_dir.write_text("not a directory")
                receipt_with(change)()

            return mutate

        def release_symlink_with_null_fingerprint():
            release_symlink()
            receipt_with(lambda document: set_key(document, "fingerprint", None))()

        def set_key(document: dict[str, Any], key: str, value: Any) -> None:
            document[key] = value

        def drop_key(document: dict[str, Any], key: str) -> None:
            del document[key]

        cases = (("forget", forget_receipt_proof, 1), ("corrupt", corrupt_manifest, 1), ("drop", drop_manifest, 0),
                 ("digest", wrong_receipt_digest, 1), ("receipt", broken_receipt, 1), ("link", receipt_symlink, 1),
                 ("release", release_symlink, 1), ("forget-bundle", forget_bundle_proof, 1),
                 ("bundle-kind", edit_entry(release_dir, lambda entry: set_key(entry, "kind", "F")), 1),
                 ("bundle-digest", edit_entry(release_dir, lambda entry: set_key(entry, "fingerprint", "0" * 64)), 1),
                 ("receipt-kind", edit_entry(receipt, lambda entry: set_key(entry, "kind", "D")), 1),
                 ("receipt-digest", edit_entry(receipt, lambda entry: set_key(entry, "fingerprint", "0" * 64)), 1),
                 ("unproved-digest", receipt_with(lambda document: set_key(document, "sha256", "0" * 64)), 1),
                 ("unproved-fingerprint", receipt_with(lambda document: set_key(document, "fingerprint", "0" * 64)), 1),
                 ("unproved-empty", receipt_with(lambda document: set_key(document, "fingerprint", "")), 1),
                 ("unproved-no-digest", receipt_with(lambda document: drop_key(document, "sha256")), 1),
                 ("unproved-no-fingerprint", receipt_with(lambda document: drop_key(document, "fingerprint")), 1),
                 ("unproved-link", unproved_symlinked_receipt, 1), ("unproved-release", unproved_symlinked_release, 1),
                 ("unproved-number", receipt_with(lambda document: set_key(document, "fingerprint", 7)), 1),
                 ("null-fingerprint-file", release_file_with(lambda document: set_key(document, "fingerprint", None)), 1),
                 ("absent-fingerprint-file", release_file_with(lambda document: drop_key(document, "fingerprint")), 1),
                 ("number-fingerprint-file", release_file_with(lambda document: set_key(document, "fingerprint", 7)), 1),
                 ("null-fingerprint-link", release_symlink_with_null_fingerprint, 1))
        for label, mutate, status in cases:
            def steps(executor: str, mutate: Callable[[], None] = mutate, status: int = status) -> dict[str, Any]:
                self.run_tool(executor, "zig")
                unlink_links()
                mutate()
                return self.run_tool(executor, "zig", status)

            outcome = self.parity(steps)
            if label == "null-fingerprint-file":
                self.assertTrue(self.detail(outcome).endswith("skipped: invalid identity.json"), self.detail(outcome))
            elif status:
                self.assertIn("is not a verified cached release", self.detail(outcome), label)
            else:
                self.assertEqual(outcome["report"][0]["state"], "applied", label)

    def test_zig_identity_and_smoke_failures_match_python(self):
        def identity(change: Callable[[dict[str, Any]], object]) -> bytes:
            document = self.zig_identity()
            change(document)
            return json.dumps(document).encode()

        def without(*path: str) -> bytes:
            def change(document: dict[str, Any]) -> None:
                target = document
                for key in path[:-1]:
                    target = target[key]
                del target[path[-1]]
            return identity(change)

        def setting(path: tuple[str, ...], value: Any) -> bytes:
            def change(document: dict[str, Any]) -> None:
                target = document
                for key in path[:-1]:
                    target = target[key]
                target[path[-1]] = value
            return identity(change)

        invalid, toolchain = "invalid identity.json", "invalid identity.json or toolchain"
        releases = self.home(".local/share/zig/releases")
        top = f"zig-0.17.1-{self.triple}"

        def broken(script: bytes) -> list[dict[str, Any]]:
            return self.zig_members(script=script, identity=self.zig_identity(script))

        cases = [
            ("not json", self.zig_members(identity=b"{"), invalid),
            ("not utf8", self.zig_members(identity=b"\xff\xfe"), invalid),
            ("list", self.zig_members(identity=b"[]"), invalid),
            ("no identity", [member for member in self.zig_members() if "identity" not in member["name"]], invalid),
            ("no schema", self.zig_members(identity=without("schema_version")), invalid),
            ("schema 2", self.zig_members(identity=setting(("schema_version",), 2)), toolchain),
            ("schema true", self.zig_members(identity=setting(("schema_version",), True)), None),
            ("schema 1.0", self.zig_members(identity=setting(("schema_version",), 1.0)), None),
            ("schema string", self.zig_members(identity=setting(("schema_version",), "1")), toolchain),
            ("no upstream", self.zig_members(identity=without("upstream")), invalid),
            ("upstream list", self.zig_members(identity=setting(("upstream",), [])), invalid),
            ("no upstream version", self.zig_members(identity=without("upstream", "version")), invalid),
            ("old version", self.zig_members(identity=setting(("upstream", "version"), "0.17.0")), toolchain),
            ("old version, no revision", self.zig_members(identity=identity(
                lambda d: (d["upstream"].update(version="0.17.0"), d["upstream"].pop("revision")))), invalid),
            ("dirty", self.zig_members(identity=setting(("downstream", "dirty"), True)), toolchain),
            ("dirty string", self.zig_members(identity=setting(("downstream", "dirty"), "false")), toolchain),
            ("no dirty", self.zig_members(identity=without("downstream", "dirty")), invalid),
            ("foreign llvm", self.zig_members(identity=setting(("llvm", "repository"), "other/llvm")), toolchain),
            ("no llvm repository", self.zig_members(identity=without("llvm", "repository")), invalid),
            ("wrong compiler digest", self.zig_members(identity=setting(("compiler_sha256",), "0" * 64)), toolchain),
            ("digest number", self.zig_members(identity=setting(("compiler_sha256",), 7)), toolchain),
            ("no compiler digest", self.zig_members(identity=without("compiler_sha256")), invalid),
            ("empty revision", self.zig_members(identity=setting(("upstream", "revision"), "")), toolchain),
            ("number revision", self.zig_members(identity=setting(("downstream", "revision"), 5)), toolchain),
            ("empty llvm revision", self.zig_members(identity=setting(("llvm", "source_revision"), "")), toolchain),
            ("no llvm revision", self.zig_members(identity=without("llvm", "source_revision")), invalid),
            ("number release tag", self.zig_members(identity=setting(("llvm", "release_tag"), 5)), toolchain),
            ("no release tag", self.zig_members(identity=without("llvm", "release_tag")), invalid),
            ("schema 2 and no revision", self.zig_members(identity=identity(
                lambda d: (d.update(schema_version=2), d["downstream"].pop("revision")))), invalid),
            ("schema 2 and no compiler digest", self.zig_members(identity=identity(
                lambda d: (d.update(schema_version=2), d.pop("compiler_sha256")))), toolchain),
            ("no lib", self.zig_members(lib=False), toolchain),
            ("not executable", self.zig_members(bin_mode=0o644), toolchain),
            ("symlinked binary", [entry(f"{top}/bin/real", ZIG, 0o755), entry(f"{top}/bin/zig", kind="symlink", link="real"),
                                  *self.zig_members()[1:]], toolchain),
            ("wrong version", broken(b'#!/bin/sh\ncase "$1" in version) echo 0.17.0;; --help) echo "' + HELP_LINE.encode()
                                      + b'";; run) printf zig-smoke-ok;; esac\n'), "staged version or help smoke failed"),
            ("failing version", broken(b'#!/bin/sh\ncase "$1" in version) echo 0.17.1; exit 3;; --help) echo "'
                                       + HELP_LINE.encode() + b'";; run) printf zig-smoke-ok;; esac\n'),
             "staged version or help smoke failed"),
            ("no help line", broken(b'#!/bin/sh\ncase "$1" in version) echo 0.17.1;; --help) echo "x ' + HELP_LINE.encode()
                                    + b'";; run) printf zig-smoke-ok;; esac\n'), "staged version or help smoke failed"),
            ("failing help", broken(b'#!/bin/sh\ncase "$1" in version) echo 0.17.1;; --help) echo "' + HELP_LINE.encode()
                                    + b'"; exit 4;; run) printf zig-smoke-ok;; esac\n'), "staged version or help smoke failed"),
            ("failing run", broken(b'#!/bin/sh\ncase "$1" in version) echo 0.17.1;; --help) echo "' + HELP_LINE.encode()
                                   + b'";; run) printf zig-smoke-ok; exit 5;; esac\n'), "staged compile/run smoke failed"),
            ("silent run", broken(b'#!/bin/sh\ncase "$1" in version) echo 0.17.1;; --help) echo "' + HELP_LINE.encode()
                                  + b'";; run) printf nothing;; esac\n'), "staged compile/run smoke failed"),
            ("exec format", broken(b"not a program\n"), f"staged smoke failed: [Errno 8] Exec format error: '{releases}/<stage>/bin/zig'"),
            ("missing interpreter", broken(b"#!/nonexistent/interpreter\n"),
             f"staged smoke failed: [Errno 2] No such file or directory: '{releases}/<stage>/bin/zig'"),
            ("run on stderr", broken(b'#!/bin/sh\ncase "$1" in version) echo 0.17.1;; --help) echo "' + HELP_LINE.encode()
                                     + b'";; run) printf zig-smoke-ok >&2;; esac\n'), None),
        ]
        for label, members, reason in cases:
            self.zig(members)
            outcome = self.single("zig", 1 if reason else 0)
            if reason:
                self.assertTrue(self.detail(outcome).endswith(f"skipped: {reason}"), (label, self.detail(outcome)))
                releases = self.home(".local/share/zig/releases")
                self.assertEqual([path.name for path in releases.iterdir()] if releases.exists() else [], [], label)
                self.assertFalse(self.home(".local/bin/zig").exists(), label)
            else:
                self.assertEqual(outcome["report"][0]["state"], "applied", label)

    def test_zig_release_listing_manifest_and_download_refusals_match_python(self):
        top = f"zig-0.17.1-{self.triple}"
        wrong_manifest = {"schema_version": 1, "product": "zig", "version": "0.17.1", "target": self.triple,
                          "source_revision": "f" * 40}

        good = self.zig

        def pinned_elsewhere() -> None:
            release = good()
            self.pin_zig(release, sha256="e" * 64)

        def listed_elsewhere() -> None:
            release = self.release("laputa-systems/zig-build", "zig", "0.17.1", tar_bytes(self.zig_members()), listed="e" * 64)
            self.pin_zig(release)

        def unlisted() -> None:
            release = good()
            self.put(f"{release.base}/SHA256SUMS", b"")

        def two_listed() -> None:
            release = good()
            self.put(f"{release.base}/SHA256SUMS", f"{release.sha256}  {release.name}\n{release.sha256}  {release.name}\n".encode())

        def no_sums() -> None:
            release = good()
            self.refuse(f"{release.base}/SHA256SUMS")

        def no_manifest() -> None:
            release = good()
            self.refuse(f"{release.base}/{release.manifest_name}")

        def bad_manifest_json() -> None:
            release = good()
            self.put(f"{release.base}/{release.manifest_name}", b"{")

        def manifest_not_object() -> None:
            release = good()
            self.put(f"{release.base}/{release.manifest_name}", b"[]")

        def manifest_digest() -> None:
            release = good()
            self.put(f"{release.base}/{release.manifest_name}", json.dumps({"schema_version": 1}).encode())

        def manifest_unlisted() -> None:
            release = good()
            self.put(f"{release.base}/SHA256SUMS", f"{release.sha256}  {release.name}\n".encode())

        def manifest_revision() -> None:
            self.pin_zig(self.release("laputa-systems/zig-build", "zig", "0.17.1", tar_bytes(self.zig_members()), manifest=wrong_manifest))

        def manifest_schema() -> None:
            document = dict(wrong_manifest, source_revision=TAG[8:], schema_version=2)
            self.pin_zig(self.release("laputa-systems/zig-build", "zig", "0.17.1", tar_bytes(self.zig_members()), manifest=document))

        def digest_mismatch() -> None:
            release = good()
            self.put(f"{release.base}/{release.name}", release.archive[:-1] + b"\0")

        def short_body() -> None:
            release = good()
            self.put(f"{release.base}/{release.name}", release.archive[:-4])

        def long_body() -> None:
            release = good()
            self.put(f"{release.base}/{release.name}", release.archive + b"x")

        def missing_archive() -> None:
            release = good()
            self.refuse(f"{release.base}/{release.name}")

        def escaping() -> None:
            self.zig(self.zig_members(extra=[entry(f"{top}/../evil", b"x")]))

        def absolute() -> None:
            self.zig(self.zig_members(extra=[entry("/abs/evil", b"x")]))

        def outside_top() -> None:
            self.zig(self.zig_members(extra=[entry("other/file", b"x")]))

        def sibling_prefix() -> None:
            self.zig(self.zig_members(extra=[entry(f"{top}-sibling/file", b"x")]))

        def not_an_archive() -> None:
            self.pin_zig(self.release("laputa-systems/zig-build", "zig", "0.17.1", b"not an archive"))

        def link_escape() -> None:
            self.zig(self.zig_members(extra=[entry(f"{top}/lib/out", kind="symlink", link="../../../../etc/passwd")]))

        def hardlink_missing() -> None:
            self.zig(self.zig_members(extra=[entry(f"{top}/lib/hard", kind="hardlink", link=f"{top}/absent")]))

        def top_is_file() -> None:
            self.zig([entry(top, b"file")])

        def two_tops() -> None:
            self.zig([entry(f"{top}/x", b"1"), entry("zig-other/y", b"2")])

        def empty_archive() -> None:
            self.zig([])

        def top_with_trailing_directory() -> None:
            self.zig(self.zig_members(extra=[entry(f"{top}/empty", kind="dir", mode=0o755)]))

        cases = (
            (pinned_elsewhere, 1, "SHA256SUMS differs from tools.lock.json"),
            (listed_elsewhere, 1, "SHA256SUMS differs from tools.lock.json"),
            (unlisted, 1, "lists no zig asset"),
            (two_listed, 1, "lists no zig asset"),
            (no_sums, 1, "lists no zig asset"),
            (no_manifest, 1, "is missing or does not match SHA256SUMS"),
            (bad_manifest_json, 1, "is missing or does not match SHA256SUMS"),
            (manifest_not_object, 1, "is missing or does not match SHA256SUMS"),
            (manifest_digest, 1, "is missing or does not match SHA256SUMS"),
            (manifest_unlisted, 1, "is missing or does not match SHA256SUMS"),
            (manifest_revision, 1, "does not describe"),
            (manifest_schema, 1, "does not describe"),
            (digest_mismatch, 1, "download failed: "),
            (short_body, 1, "download failed: "),
            (long_body, 1, "download failed: "),
            (missing_archive, 1, "download failed: "),
            (escaping, 1, "archive contains an invalid path"),
            (absolute, 1, "archive contains an invalid path"),
            (outside_top, 1, "archive contains an invalid path"),
            (sibling_prefix, 1, "archive contains an invalid path"),
            (not_an_archive, 1, "archive contains an invalid path"),
            (link_escape, 1, "archive could not be extracted"),
            (hardlink_missing, 1, "archive could not be extracted"),
            (top_is_file, 1, "archive could not be extracted"),
            (two_tops, 1, "archive contains an invalid path"),
            (empty_archive, 1, "archive could not be extracted"),
            (top_with_trailing_directory, 0, ""),
        )
        for prepare, status, reason in cases:
            self.urls.clear()
            self.publish()
            prepare()
            outcome = self.single("zig", status)
            if status:
                self.assertIn(reason, self.detail(outcome), prepare.__name__)
                self.assertFalse(self.home(".local/bin/zig").exists(), prepare.__name__)
            else:
                self.assertEqual(outcome["report"][0]["state"], "applied", prepare.__name__)

    def test_zig_keeps_an_installed_release_when_the_listing_is_missing_like_python(self):
        release = self.zig()

        def steps(executor: str) -> list[Any]:
            fresh = self.run_tool(executor, "zig")
            self.put(f"{release.base}/SHA256SUMS", b"")
            kept = self.run_tool(executor, "zig")
            return [fresh, kept]

        fresh, kept = self.parity(steps, prepare=self.zig)
        self.assertEqual(kept["report"][0]["state"], "applied")
        self.assertEqual([line for line in kept["stderr"] if line.startswith("!")],
                         [f"! Warning: keeping installed zig ({TAG} lists no zig asset for {self.triple}; will retry next run)"])

    def test_zig_managed_layout_refusals_match_python(self):
        self.zig()
        home = self.home()

        def state_link():
            (home / ".local/state/dl").mkdir(parents=True, exist_ok=True)
            (home / ".local/state/dl/zig").symlink_to(home / "elsewhere")

        def zig_home_file():
            (home / ".local/share").mkdir(parents=True, exist_ok=True)
            (home / ".local/share/zig").write_text("file")

        def releases_link():
            (home / ".local/share/zig").mkdir(parents=True, exist_ok=True)
            (home / ".local/share/zig/releases").symlink_to(home)

        def foreign_launcher():
            (home / ".local/bin").mkdir(parents=True, exist_ok=True)
            (home / ".local/bin/zig").write_text("#!/bin/sh\nexit 0\n")
            (home / ".local/bin/zig").chmod(0o755)

        def foreign_current():
            (home / ".local/share/zig").mkdir(parents=True, exist_ok=True)
            (home / ".local/share/zig/current").symlink_to(home)
            (home / ".local/state/dl").mkdir(parents=True, exist_ok=True)
            (home / ".local/state/dl/zig").write_text("x\n")

        def relative_current():
            (home / ".local/share/zig").mkdir(parents=True, exist_ok=True)
            (home / ".local/share/zig/current").symlink_to("releases/x")
            (home / ".local/state/dl").mkdir(parents=True, exist_ok=True)
            (home / ".local/state/dl/zig").write_text("x\n")

        def unrecorded_current():
            (home / ".local/share/zig/releases").mkdir(parents=True, exist_ok=True)
            (home / ".local/share/zig/current").symlink_to(home / ".local/share/zig/releases/x")

        def launcher_elsewhere():
            (home / ".local/bin").mkdir(parents=True, exist_ok=True)
            (home / ".local/bin/zig").symlink_to(home / "elsewhere")
            (home / ".local/state/dl").mkdir(parents=True, exist_ok=True)
            (home / ".local/state/dl/zig").write_text("x\n")

        def unrecorded_launcher():
            (home / ".local/bin").mkdir(parents=True, exist_ok=True)
            (home / ".local/bin/zig").symlink_to(home / ".local/share/zig/current/bin/zig")

        def stray_receipt():
            (home / ".local/share/zig/releases").mkdir(parents=True, exist_ok=True)
            (home / f".local/share/zig/releases/.{TAG}-{self.triple}.json").write_text("{}")

        def pre_existing_release():
            (home / ".local/share/zig/releases").mkdir(parents=True, exist_ok=True)
            (home / f".local/share/zig/releases/{TAG}-{self.triple}").mkdir()

        cases = ((state_link, "is not a managed state file"), (zig_home_file, "is not a managed directory"),
                 (releases_link, "is not a managed directory"), (foreign_launcher, "is not a managed launcher"),
                 (launcher_elsewhere, "is not a managed launcher"), (unrecorded_launcher, "is not a managed launcher"),
                 (foreign_current, "is not a managed release link"), (relative_current, "is not a managed release link"),
                 (unrecorded_current, "is not a managed release link"), (stray_receipt, "already exists"),
                 (pre_existing_release, "is not a verified cached release"))
        for prepare, reason in cases:
            outcome = self.single("zig", 1, prepare=prepare)
            self.assertIn(reason, self.detail(outcome), prepare.__name__)

    def test_zig_lock_problems_match_python(self):
        release = self.zig()

        def edit(change: Callable[[dict[str, Any]], None]) -> Callable[[], None]:
            def prepare() -> None:
                self.pin_zig(release)
                document = json.loads(self.lock.read_text())
                change(document["tools"]["zig"])
                self.lock.write_text(json.dumps(document))
            return prepare

        asset = lambda entry: entry["assets"][self.triple]  # noqa: E731
        cases = (
            (edit(lambda entry: entry["assets"].clear()), "tools.lock.json has no zig asset"),
            (edit(lambda entry: entry.pop("tag")), "tools.lock.json has no zig asset"),
            (edit(lambda entry: entry.update(tag="")), "tools.lock.json has no zig asset"),
            (edit(lambda entry: asset(entry).update(name="")), "tools.lock.json has no zig asset"),
            (edit(lambda entry: asset(entry).update(size=0)), "tools.lock.json has no zig asset"),
            (edit(lambda entry: asset(entry).update(size=True)), "tools.lock.json has no zig asset"),
            (edit(lambda entry: asset(entry).update(sha256="")), "tools.lock.json has no zig asset"),
            (edit(lambda entry: asset(entry).update(name=7)), "tools.lock.json has no zig asset"),
            (edit(lambda entry: entry.update(tag="release-abc")), "invalid release tag or asset"),
            (edit(lambda entry: entry.update(tag=release.tag.upper())), "invalid release tag or asset"),
            (edit(lambda entry: asset(entry).update(name="zig-0.17.0-x.tar.xz")), "invalid release tag or asset"),
        )
        for prepare, reason in cases:
            outcome = self.single("zig", 1, prepare=prepare)
            self.assertIn(reason, self.detail(outcome))
            self.lock.write_text(json.dumps(json.loads(self.lock.read_text())))
            self.pin_zig(release)

    def test_zig_lock_with_a_short_digest_is_unchecked_like_python(self):
        release = self.zig()
        self.put(f"{release.base}/SHA256SUMS", f"abc  {release.name}\n".encode())
        self.pin_zig(release, sha256="abc")
        outcome = self.single("zig", 1)
        self.assertIn(f"laputa-systems/zig-build {TAG} has no {self.triple} artifact", self.detail(outcome))

    def test_node_build_install_and_reuse_match_python(self):
        self.require_triple("aarch64-apple-darwin", "x86_64-unknown-linux-musl")
        self.node()
        release_dir = self.home(f".local/share/node-build/{TAG}")

        def steps(executor: str) -> list[Any]:
            fresh = self.run_tool(executor, "node-build")
            repeat = self.run_tool(executor, "node-build")
            self.home(".local/bin/node-build").unlink()
            self.home(".local/state/dl/node-build").unlink()
            reused = self.run_tool(executor, "node-build")
            return [fresh, repeat, reused]

        fresh, repeat, reused = self.parity(steps)
        self.assertEqual([item["report"][0]["state"] for item in (fresh, repeat, reused)], ["applied"] * 3)
        self.assertIn(f"↓ Downloading node-build {TAG} ({self.triple}) ...", fresh["stdout"])
        self.assertEqual(repeat["stdout"], [f"· node-build is current ({TAG})"])
        self.assertEqual(sum(line.startswith("↓") for line in reused["stdout"]), 0)
        self.assertTrue((release_dir / "node/bin/node").is_file())
        self.assertEqual(os.readlink(self.home(".local/bin/node-build")), str(release_dir / "node/bin/node"))

    def test_node_build_picks_the_first_listed_candidate_like_python(self):
        self.require_triple("aarch64-apple-darwin", "x86_64-unknown-linux-musl")
        newest = "release-" + "1" * 40
        self.node(tag=OTHER_TAG)
        self.node(tag=newest)
        self.put("https://github.com/laputa-systems/node-build/releases.atom",
                 atom("laputa-systems/node-build", [OTHER_TAG, newest, "unrelated", "release-" + "2" * 40]))
        self.put(f"https://github.com/laputa-systems/node-build/releases/download/{'release-' + '2' * 40}/SHA256SUMS", b"")
        outcome = self.single("node-build", 0)
        self.assertEqual(outcome["report"][0]["state"], "applied")
        self.assertTrue(self.home(f".local/share/node-build/{'release-' + '2' * 40}").exists() is False)
        self.assertTrue(self.home(f".local/share/node-build/{newest}").exists())

    def test_node_build_release_discovery_refusals_match_python(self):
        self.require_triple("aarch64-apple-darwin", "x86_64-unknown-linux-musl")
        feed = "https://github.com/laputa-systems/node-build/releases.atom"
        unlisted = lambda: (self.node(), self.put(f"https://github.com/laputa-systems/node-build/releases/download/{TAG}/SHA256SUMS", b""))  # noqa: E731
        short = lambda: (self.node(), self.put(f"https://github.com/laputa-systems/node-build/releases/download/{TAG}/SHA256SUMS", f"abc  node-20.1.0-{self.triple}.tar.xz\n".encode()))  # noqa: E731
        cases = (
            (lambda: self.put(feed, atom("laputa-systems/node-build", [])), "no release found"),
            (lambda: self.put(feed, b"<feed></feed>"), "no release found"),
            (lambda: (self.node(), self.refuse(feed)), "no release found"),
            (lambda: (self.node(), self.refuse(feed), self.home(".local/bin/node-build").mkdir(parents=True)), "no release found"),
            (lambda: (self.node(), self.put(feed, atom("laputa-systems/node-build", ["v1", "latest"]))), "no release found"),
            (unlisted, "no release found"),
            (short, "has no"),
        )
        for prepare, reason in cases:
            self.urls.clear()
            self.publish()
            outcome = self.single("node-build", 1, prepare=prepare)
            self.assertIn(reason, self.detail(outcome))

    def test_node_build_tries_only_five_candidates_like_python(self):
        self.require_triple("aarch64-apple-darwin", "x86_64-unknown-linux-musl")
        self.node(tag=OTHER_TAG)
        crowd = [f"release-{index}" + "0" * 39 for index in range(5)]
        self.put("https://github.com/laputa-systems/node-build/releases.atom", atom("laputa-systems/node-build", [OTHER_TAG, *crowd]))
        outcome = self.single("node-build", 1)
        self.assertIn("no release found", self.detail(outcome))
        self.put("https://github.com/laputa-systems/node-build/releases.atom", atom("laputa-systems/node-build", [OTHER_TAG, *crowd[1:]]))
        outcome = self.single("node-build", 0)
        self.assertEqual(outcome["report"][0]["state"], "applied")

    def test_node_build_keeps_an_installed_launcher_when_unchecked_like_python(self):
        self.require_triple("aarch64-apple-darwin", "x86_64-unknown-linux-musl")

        def steps(executor: str) -> list[Any]:
            fresh = self.run_tool(executor, "node-build")
            self.home(".local/bin/node-build").unlink()
            self.home(".local/bin/node-build").write_text("#!/bin/sh\n")
            self.home(".local/bin/node-build").chmod(0o755)
            self.node_feed([])
            return [fresh, self.run_tool(executor, "node-build")]

        _, kept = self.parity(steps, prepare=self.node)
        self.assertEqual(kept["report"][0]["state"], "applied")
        self.assertEqual(kept["stderr"], ["! Warning: keeping installed node-build (no release found; will retry next run)"])

    def test_node_build_manifest_download_and_archive_refusals_match_python(self):
        self.require_triple("aarch64-apple-darwin", "x86_64-unknown-linux-musl")
        base_url = f"https://github.com/laputa-systems/node-build/releases/download/{TAG}"
        name = f"node-20.1.0-{self.triple}.tar.xz"
        manifest = f"node-20.1.0-{self.triple}.manifest.json"

        def served(change: Callable[[SimpleNamespace], None]) -> Callable[[], None]:
            def prepare() -> None:
                change(self.node())
            return prepare

        def with_members(members: list[dict[str, Any]]) -> Callable[[], SimpleNamespace]:
            return lambda: self.node(members)

        nodes = self.home(".local/share/node-build")
        wrong = {"schema_version": 1, "product": "node", "version": "20.1.0", "target": self.triple, "source_revision": "f" * 40}
        refusals = (
            (served(lambda r: self.refuse(f"{base_url}/{manifest}")), "is missing or does not match SHA256SUMS"),
            (served(lambda r: self.put(f"{base_url}/{manifest}", b"nope")), "is missing or does not match SHA256SUMS"),
            (lambda: self.node(manifest=wrong), "does not describe"),
            (lambda: self.node(manifest=dict(wrong, source_revision=TAG[8:], version="20.1.1")), "does not describe"),
            (lambda: self.node(listed="e" * 64), "download failed: "),
            (served(lambda r: self.put(f"{base_url}/{name}", r.archive[:-1])), "download failed: "),
            (served(lambda r: self.refuse(f"{base_url}/{name}")), "download failed: "),
            (lambda: self.node(served=b"not an archive"), "download failed: "),
            (lambda: (self.release("laputa-systems/node-build", "node", "20.1.0", b"not an archive"), self.node_feed([TAG])),
             "archive contains an invalid path"),
            (with_members([entry("../node/bin/node", NODE, 0o755)]), "archive contains an invalid path"),
            (with_members([entry("/node/bin/node", NODE, 0o755)]), "archive contains an invalid path"),
            (with_members([entry("node/bin/node", NODE, 0o644)]), "archive is missing node/bin/node"),
            (with_members([entry("node/LICENSE", b"x")]), "archive is missing node/bin/node"),
            (with_members([entry("node/bin/node", kind="dir", mode=0o755)]), "archive is missing node/bin/node"),
            (with_members([entry("node/bin/node", b"#!/bin/sh\nexit 1\n", 0o755)]), "staged node binary does not run"),
            (with_members([entry("node/bin/node", b"not a program\n", 0o755)]),
             f"OSError: [Errno 8] Exec format error: '{nodes}/<stage>/node/bin/node'"),
            (with_members([entry("node/bin/node", b"#!/nonexistent/interpreter\n", 0o755)]),
             f"FileNotFoundError: [Errno 2] No such file or directory: '{nodes}/<stage>/node/bin/node'"),
            (with_members([entry("node/bin/node", NODE, 0o755), entry("node/link", kind="symlink", link="../../../x")]),
             "archive could not be extracted"),
        )
        for prepare, reason in refusals:
            self.urls.clear()
            self.publish()
            outcome = self.single("node-build", 1, prepare=prepare)
            self.assertIn(reason, self.detail(outcome))
            self.assertFalse(self.home(f".local/share/node-build/{TAG}").exists())

    def test_node_build_existing_release_directory_matches_python(self):
        self.require_triple("aarch64-apple-darwin", "x86_64-unknown-linux-musl")
        self.node()

        def steps(executor: str) -> list[Any]:
            self.run_tool(executor, "node-build")
            self.home(".local/bin/node-build").unlink()
            self.home(".local/state/dl/node-build").unlink()
            node = self.home(".local/share/node-build", TAG, "node/bin/node")
            node.write_text("#!/bin/sh\nexit 1\n")
            broken = self.run_tool(executor, "node-build", 1)
            node.chmod(0o644)
            plain = self.run_tool(executor, "node-build", 1)
            node.unlink()
            missing = self.run_tool(executor, "node-build", 1)
            node.write_text("not a program\n")
            node.chmod(0o755)
            malformed = self.run_tool(executor, "node-build", 1)
            return [broken, plain, missing, malformed]

        broken, plain, missing, malformed = self.parity(steps)
        for outcome in (broken, plain, missing):
            self.assertIn("already exists", self.detail(outcome))
        self.assertIn("OSError: [Errno 8] Exec format error", self.detail(malformed))

    def test_uv_install_and_current_match_python(self):
        asset = f"uv-{self.uv_target()}"
        uvx = UV.replace(b"uv ", b"uvx ")
        self.uv([entry(f"{asset}/uvx", uvx, 0o755), entry(f"{asset}/uv", UV, 0o755)])

        def steps(executor: str) -> list[Any]:
            fresh = self.run_tool(executor, "uv")
            repeat = self.run_tool(executor, "uv")
            self.home(".local/bin/uvx").unlink()
            reinstalled = self.run_tool(executor, "uv")
            self.home(".local/bin/uv").unlink()
            restored = self.run_tool(executor, "uv")
            self.home(".local/state/dl/uvx").write_text("stale\n")
            refreshed = self.run_tool(executor, "uv")
            return [fresh, repeat, reinstalled, restored, refreshed]

        fresh, repeat, reinstalled, restored, refreshed = self.parity(steps)
        self.assertEqual([item["report"][0]["state"] for item in (fresh, repeat, reinstalled, restored, refreshed)], ["applied"] * 5)
        self.assertEqual([line for line in fresh["stdout"] if line.startswith("✓ Installed ")],
                         [f"✓ Installed {self.home('.local/bin', name)}" for name in ("uv", "uvx")])
        for name, body in (("uv", UV), ("uvx", uvx)):
            self.assertEqual(fresh["tree"][f".local/bin/{name}"], f"file 711 text:{body.decode()}")
            self.assertEqual(fresh["tree"][f".local/state/dl/{name}"], 'file 644 text:"abc123"\n')
        self.assertEqual(restored["stdout"][0], f"↓ Downloading uv-{self.uv_target()}.tar.gz ...")
        self.assertEqual(refreshed["stdout"][0], f"↓ Downloading uv-{self.uv_target()}.tar.gz ...")
        self.assertEqual(repeat["stdout"], ["· uv is current (0.9.0)"])
        self.assertEqual(reinstalled["stdout"][0], f"↓ Downloading uv-{self.uv_target()}.tar.gz ...")
        self.assertEqual(self.home(".local/state/dl/uv").read_text(), '"abc123"\n')
        self.assertEqual(self.home(".local/bin/uv").stat().st_mode & 0o777, 0o711)

    @unittest.skipIf(xsh_prepared.recording(), "checks XSH's partial install")
    def test_uv_partial_install_with_unusable_second_member(self):
        asset = f"uv-{self.uv_target()}"
        first = entry(f"{asset}/uv", UV, 0o755)
        cases = {
            "missing": [],
            "link to the first member": [entry(f"{asset}/uvx", kind="symlink", link="uv")],
        }
        if os.geteuid() != 0:
            cases["unreadable"] = [entry(f"{asset}/uvx", UV, 0)]
        for case, extra in cases.items():
            with self.subTest(case=case):
                self.reset_home()
                self.uv([first, *extra])
                outcome = self.run_tool(self.fixture.executor, "uv", 1)
                self.assertIn("does not contain uvx", self.detail(outcome))
                self.assertEqual(outcome["stdout"][-1], f"✓ Installed {self.home('.local/bin/uv')}")
                self.assertEqual(self.home(".local/bin/uv").read_bytes(), UV)
                self.assertEqual(self.home(".local/state/dl/uv").read_text(), '"abc123"\n')
                self.assertNotIn(".local/bin/uvx", outcome["tree"])
                self.assertNotIn(".local/state/dl/uvx", outcome["tree"])

    def test_uv_repeated_member_keeps_the_last_match(self):
        asset = f"uv-{self.uv_target()}"
        self.uv([entry(f"{asset}/uv", b"earlier", 0o755), entry(f"{asset}/uvx", UV, 0o755),
                 entry(f"{asset}/uv", UV, 0o755)])
        self.single("uv", 0)
        self.assertEqual(self.home(".local/bin/uv").read_bytes(), UV)

    @unittest.skipIf(xsh_prepared.recording(), "checks XSH's gzip validation")
    def test_uv_refuses_a_bad_gzip_trailer_despite_matching_release_digest(self):
        asset = f"uv-{self.uv_target()}"
        archive = bytearray(tar_bytes([entry(f"{asset}/uv", UV, 0o755), entry(f"{asset}/uvx", UV, 0o755)], "w:gz"))
        archive[-8] ^= 1
        corrupt = bytes(archive)
        self.uv(served=corrupt, sums=f"{digest(corrupt)}  {asset}.tar.gz\n")
        outcome = self.run_tool(self.fixture.executor, "uv", 1)
        self.assertIn("does not contain uv", self.detail(outcome))
        self.assertNotIn(".local/bin/uv", outcome["tree"])
        self.assertNotIn(".local/state/dl/uv", outcome["tree"])

    def test_uv_unchecked_and_download_refusals_match_python(self):
        feed = "https://github.com/astral-sh/uv/releases.atom"
        target = self.uv_target()
        url = f"https://github.com/astral-sh/uv/releases/download/0.9.0/uv-{target}.tar.gz"
        good = [entry(f"uv-{target}/uv", UV, 0o755), entry(f"uv-{target}/uvx", UV, 0o755)]
        archive = tar_bytes(good, "w:gz")
        cases = (
            (lambda: self.put(feed, atom("astral-sh/uv", [])), "no release found"),
            (lambda: (self.uv(), self.refuse(feed)), "no release found"),
            (lambda: self.uv(etag=None), "is not available in 0.9.0"),
            (lambda: (self.uv(), self.refuse(url)), "is not available in 0.9.0"),
            (lambda: (self.uv(), self.put(url, archive, {"ETag": "  "})), "is not available in 0.9.0"),
            (lambda: (self.uv(), self.put(url, archive, {"etag": '"lower"'}), self.refuse(url + ".sha256")), "checksum download failed"),
            (lambda: self.uv(sums=""), "checksum mismatch"),
            (lambda: self.uv(sums=f"{'0' * 64}  uv-{target}.tar.gz\n"), "checksum mismatch"),
            (lambda: self.uv(sums=f"abc  uv-{target}.tar.gz\n"), "checksum mismatch"),
            (lambda: self.uv(sums=f"{digest(archive)}  other.tar.gz\n"), "checksum mismatch"),
            (lambda: self.uv([entry(f"uv-{target}/uvx", UV, 0o755)]), "does not contain uv"),
            (lambda: self.uv([entry(f"uv-{target}/uv", UV, 0o755)]), "does not contain uvx"),
            (lambda: self.uv([entry(f"uv-{target}/uv", UV, 0o755), entry(f"uv-{target}/uvx", kind="dir", mode=0o755)]),
             "does not contain uvx"),
            (lambda: self.uv([entry("other/uv", UV), entry("other/uvx", UV)]), "does not contain uv"),
        )
        for prepare, reason in cases:
            self.urls.clear()
            self.publish()
            outcome = self.single("uv", 1, prepare=prepare)
            self.assertIn(reason, self.detail(outcome))

    def test_uv_codesign_failure_matches_python(self):
        if "darwin" not in self.triple:
            self.skipTest("only macOS signs installed binaries")
        self._script("bin/codesign", "#!/bin/sh\nexit 1\n")
        asset = f"uv-{self.uv_target()}"
        self.uv([entry(f"{asset}/uv", BAD_MACHO, 0o755), entry(f"{asset}/uvx", UV, 0o755)])
        outcome = self.single("uv", 1)
        self.assertRegex(self.detail(outcome), r"^InstallError: command failed \(\d+\): codesign -fs - .*/\.local/bin/<stage>$")

    def test_commands_run_with_the_managed_node_on_the_path_like_python(self):
        self.require_triple("aarch64-apple-darwin", "x86_64-unknown-linux-musl")
        seen = self.root / "seen"
        recorder = b'#!/bin/sh\nprintf "%s\\n" "$PATH" >> "$HOME/../seen"\n'
        zig = ZIG.replace(b"#!/bin/sh\n", recorder, 1)
        self.zig(self.zig_members(script=zig))
        self.node([entry("node/bin/node", NODE.replace(b"#!/bin/sh\n", recorder, 1), 0o755)])
        managed = self.root / "home/.local/share/nodejs/current/bin"

        def prepare(mode: int = 0o755) -> Callable[[], None]:
            def stage() -> None:
                managed.mkdir(parents=True)
                (managed / "node").write_text("#!/bin/sh\nexit 0\n")
                (managed / "node").chmod(mode)
                seen.unlink(missing_ok=True)
            return stage

        def steps(executor: str) -> list[Any]:
            outcomes = [self.run_tool(executor, "zig"), self.run_tool(executor, "node-build")]
            paths = seen.read_text().splitlines()
            return [outcomes, paths]

        _, paths = self.parity(steps, prepare=prepare())
        self.assertEqual(len(paths), 4)
        self.assertTrue(all(path.startswith(f"{managed}:") for path in paths))
        _, inert = self.parity(steps, prepare=prepare(0o644))
        self.assertEqual(len(inert), 4)
        self.assertFalse(any(str(managed) in path for path in inert))

    def test_uv_record_is_the_stripped_etag_like_python(self):
        self.uv(etag='  "padded"  ')
        self.single("uv", 0)
        self.assertEqual(self.home(".local/state/dl/uv").read_text(), '"padded"\n')

    @unittest.skipIf(xsh_prepared.recording(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        source = xsh_prepared.FIXTURES / self.fixture.module / "XshToolsBundlesTests.test_uv_record_is_the_stripped_etag_like_python.json"
        recorded = json.loads(source.read_text())
        self.uv(etag='  "padded"  ')
        self.reset_home()
        observation = self.run_tool(self.fixture.executor, "uv")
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

    @unittest.skipIf(xsh_prepared.recording(), "checks skipping a recorded fixture")
    def test_unrecorded_host_skips_replay(self):
        result = unittest.TestResult()
        test = XshToolsBundlesTests("test_uv_record_is_the_stripped_etag_like_python")
        with mock.patch(f"{__name__}.RECORDED_TRIPLE", "unavailable"):
            test.run(result)
        self.assertEqual(result.failures, [])
        self.assertEqual(result.errors, [])
        self.assertEqual(result.skipped, [(test, f"needs a Linux recording of the Python executor for {self.triple}")])

    def test_uv_identity_ignores_the_body_of_a_server_that_ignores_range(self):
        release = self.uv()
        sizes = (128 * 1024, 4 * 1024**3 + 1)

        def steps(executor: str) -> list[Any]:
            fresh = self.run_tool(executor, "uv")
            repeats = []
            for size in sizes:
                body = self.served / f"unranged-{size}"
                with body.open("wb") as stream:
                    stream.truncate(size)
                self.urls[release.url]["path"] = str(body)
                self.publish()
                repeats.append(self.run_tool(executor, "uv"))
            self.put(release.url, release.archive, {"ETag": '"abc123"'})
            return [fresh, *repeats]

        for repeat in self.parity(steps)[1:]:
            self.assertEqual(repeat["stdout"], ["· uv is current (0.9.0)"])

    def test_probe_reads_a_bounded_body_and_falls_back_to_head_past_it(self):
        names = {"short": 10, "limit": 65536, "over": 65537, "large": 4 * 1024**3 + 1}
        for name, size in names.items():
            body = self.served / f"probe-{name}"
            with body.open("wb") as stream:
                stream.truncate(size)
            self.urls[f"https://example.test/{name}"] = {"path": str(body), "etag": '"served"'}
        self.urls["https://example.test/over-ranged-only"] = {**self.urls["https://example.test/over"], "status_unranged": 500}
        self.refuse("https://example.test/missing")
        urls = [f"https://example.test/{name}" for name in (*names, "over-ranged-only", "missing")]
        result = subprocess.run(
            [base.XSH, str(base.SOURCE / "test_probe_driver.xsh"), "--", *urls],
            env={**self.xsh_env, "SYNC_XSH_OFFLINE_URLS": str(self.root / "urls.json"),
                 "XSH_MODULE_PATH": f"{base.XSH_BUILDLIB}:{base.SOURCE}"},
            text=True, capture_output=True, timeout=60, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [
            'ok 200 10 "served"', 'ok 200 65536 "served"', 'ok 200 0 "served"', 'ok 200 0 "served"', 'ok 200 0 "served"',
            "err HTTP status 404"])

    def test_uv_keeps_an_installed_launcher_when_unchecked_like_python(self):
        def steps(executor: str) -> list[Any]:
            fresh = self.run_tool(executor, "uv")
            self.home(".local/bin/uvx").unlink()
            self.put("https://github.com/astral-sh/uv/releases.atom", atom("astral-sh/uv", []))
            return [fresh, self.run_tool(executor, "uv")]

        _, kept = self.parity(steps, prepare=self.uv)
        self.assertEqual(kept["stderr"], ["! Warning: keeping installed uv (no release found; will retry next run)"])
        self.assertEqual(kept["report"][0]["state"], "applied")

    def test_zig_node_build_and_uv_probe_reports_match_python(self):
        self.require_triple("aarch64-apple-darwin", "x86_64-unknown-linux-musl")
        self.zig()
        self.node()
        self.uv()

        def steps(executor: str) -> Any:
            names = ("zig", "node-build", "uv")
            applied = [self.run_tool(executor, name) for name in names]
            for name in names:
                self.home(".local/bin", name).unlink()
            result = self.sync_with(executor, "tools", *names, "--json", status=0)
            return applied, json.loads(result.stdout.splitlines()[-1])["tasks"]

        applied, reinstalled = self.parity(steps)
        self.assertEqual([item["report"][0]["state"] for item in applied], ["applied"] * 3)
        self.assertEqual([task["state"] for task in reinstalled], ["applied"] * 3)


def load_tests(loader: unittest.TestLoader, tests: unittest.TestSuite, pattern: str | None) -> unittest.TestSuite:
    """Run only this module's tests, not the ones the XSH integration base class already runs."""
    own = vars(XshToolsBundlesTests)
    return unittest.TestSuite(XshToolsBundlesTests(name) for name in loader.getTestCaseNames(XshToolsBundlesTests) if name in own)


if __name__ == "__main__":
    unittest.main()
