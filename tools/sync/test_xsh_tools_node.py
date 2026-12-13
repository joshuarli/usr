"""The XSH Node.js, npm, pnpm, agent-browser and dsh installers on disposable homes, replayed against fixtures recorded from Python sync."""

from __future__ import annotations

import base64
import functools
import gzip
import hashlib
import io
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
from collections.abc import Callable
from pathlib import Path
from typing import Any, TypeIs

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_integration  # noqa: E402
import xsh_prepared  # noqa: E402

NODE_DIGESTS = {
    "darwin-arm64": "ed2461748e9a1e17ade92ec7b2a55c23ec72f09b6ff7eeb00202bd788484a15c",
    "linux-arm64-musl": "670be6eca85943fb8960e036126976e0ffff655ccfed705b388ac221710c3d13",
    "linux-x64-musl": "ef5f1552b595f6d76856934f92512460cfdd62035384e4677c79f7689ae3c141",
}
NODE_TARGETS = {("darwin", "arm64"): "darwin-arm64", ("linux", "aarch64"): "linux-arm64-musl", ("linux", "x86_64"): "linux-x64-musl"}
HOST = NODE_TARGETS.get(("darwin" if sys.platform == "darwin" else "linux", os.uname().machine))
PNPM_ASSETS = {"darwin-arm64": "pnpm-darwin-arm64.tar.gz", "linux-arm64-musl": "pnpm-linux-arm64-musl.tar.gz",
               "linux-x64-musl": "pnpm-linux-x64-musl.tar.gz"}
BROWSER_ASSETS = {"darwin-arm64": "agent-browser-darwin-arm64", "linux-arm64-musl": "agent-browser-linux-musl-arm64",
                  "linux-x64-musl": "agent-browser-linux-musl-x64"}
MIRROR = "https://mirror.17166969.xyz/current"
PNPM_API = "https://api.github.com/repos/pnpm/pnpm/releases/latest"
BROWSER_API = "https://api.github.com/repos/vercel-labs/agent-browser/releases/latest"
SKILLS = ("core", "webmcp-gen", "modern-web-guidance")
STALE_ROW = b"- id: tool-ralph\n  disabled: true\n"
PATCH = b"- id: tool-alpha\n  disabled: false\n" + STALE_ROW + b"- id: tool-beta\n  disabled: true\n"
NODE_PATH = "<root>/home/.local/share/nodejs/current/bin"

FAKE_NPM = r"""#!/bin/sh
printf 'npm %s | %s\n' "$*" "${PATH%%:*}" >> "$FAKE_LOG"
fixtures="$NPM_FIXTURES"
case "$1" in
--version) echo @VERSION@ ;;
view)
  file="$fixtures/view/$(printf '%s' "$2" | tr '/@' '__')"
  [ -f "$file" ] || exit 1
  cat "$file"
  ;;
install)
  [ ! -f "$fixtures/fail-install" ] || exit 1
  while [ "$1" != "--prefix" ]; do shift; done
  prefix="$2"
  shift 2
  [ ! -f "$fixtures/appear" ] || mkdir -p "$(cat "$fixtures/appear")"
  for spec in "$@"; do
    name="${spec%@*}"
    dir="$prefix/lib/node_modules/$name"
    mkdir -p "$dir/bin" "$prefix/bin"
    printf '#!/bin/sh\necho %s\n' "$spec" > "$dir/bin/run"
    chmod 755 "$dir/bin/run"
    case "$name" in
      command-code) bin=cmd ;;
      cf) bin=cf ;;
      @deepseek-ai/dsh) bin=dsh ;;
      @deepseek-harness-tui/dsh-tui) bin=dsh-tui; [ ! -f "$fixtures/cordis.patch.yml" ] || cp "$fixtures/cordis.patch.yml" "$dir/cordis.patch.yml" ;;
    esac
    [ -f "$fixtures/no-bin" ] || [ -f "$fixtures/no-bin-$bin" ] || ln -sf "../lib/node_modules/$name/bin/run" "$prefix/bin/$bin"
  done
  ;;
uninstall)
  [ ! -f "$fixtures/fail-uninstall" ] || exit 1
  while [ "$1" != "--prefix" ]; do shift; done
  rm -rf "$2/lib/node_modules/$3"
  ;;
esac
"""
FAKE_NODE = """#!/bin/sh
printf 'node %s | %s\\n' "$*" "${PATH%%:*}" >> "$FAKE_LOG"
case "$1" in -p) echo @VERSION@ ;; *) echo v@VERSION@ ;; esac
"""
FAKE_PNPM = "#!/bin/sh\nprintf 'pnpm %s\\n' \"$*\" >> \"$FAKE_LOG\"\necho 10.1.0\n"


def tar_bytes(members: dict[str, bytes | None], *, compression: str, modes: dict[str, int] | None = None,
              executable: tuple[str, ...] = ()) -> bytes:
    """A tar archive; a `None` body is a directory and `bin/` members and `executable` names are 0755."""
    stream = io.BytesIO()
    with (tarfile.open(fileobj=stream, mode="w:xz") if compression == "xz" else tarfile.open(fileobj=stream, mode="w")) as bundle:
        for name, body in members.items():
            info = tarfile.TarInfo(name)
            info.mode = (modes or {}).get(name, 0o755 if body is None or name.startswith("bin/") or name in executable else 0o644)
            if body is None:
                info.type = tarfile.DIRTYPE
                bundle.addfile(info)
            else:
                info.size = len(body)
                bundle.addfile(info, io.BytesIO(body))
    return gzip.compress(stream.getvalue(), mtime=0) if compression == "gz" else stream.getvalue()


Run = tuple[tuple[str, ...], int] | tuple[tuple[str, ...], int, str]
Step = Run | Callable[[], object]


def is_run(item: Step) -> TypeIs[Run]:
    return isinstance(item, tuple)


@unittest.skipUnless(test_integration.XSH, xsh_prepared.unavailable())
class XshNodeToolsTests(test_integration.XshToolsFixture):
    """Each tool runs on reset homes and every observable effect is checked against the fixtures in
    `tools/sync/fixtures/test_xsh_tools_node`."""

    def setUp(self) -> None:
        super().setUp()
        if HOST is None:
            self.skipTest("no Node.js mirror build for this host")
        self.fixture = xsh_prepared.Fixture(self, self.root)
        self.target = HOST
        self.node_version = "26.13.1" if self.target == "linux-arm64-musl" else "26.14.0"
        self.log = self.root / "fake.log"
        self.fixtures = self.root / "npm-fixtures"
        (self.fixtures / "view").mkdir(parents=True)
        self._script("bin/npm", FAKE_NPM.replace("@VERSION@", "9.9.9"))
        self._script("bin/node", FAKE_NODE.replace("@VERSION@", "26.14.0"))
        self._script("bin/getconf", "#!/bin/sh\nexit 1\n")
        for env in (self.env, self.xsh_env):
            env.update(PYTHONDONTWRITEBYTECODE="1", PATH=f"{self.root / 'bin'}:/usr/bin:/bin:/usr/sbin:/sbin", FAKE_LOG=str(self.log), NPM_FIXTURES=str(self.fixtures),
                       SYNC_JOBS="1", SYNC_VERBOSE="1")
        self.pristine = {name: (self.root / "tools/sync" / name).read_text()
                         for name in ("sync_node.xsh",)}
        self.mirror_asset = f"node-v{self.node_version}-{self.target}.tar.xz"
        self.urls: dict[str, Path | int] = {}
        self.serve({})
        self.log.write_text("")

    def serve(self, urls: dict[str, Path | int]) -> None:
        """Answer the listed URLs from files or with an HTTP status; every other URL is refused."""
        fixtures = self.root / "urls.json"
        fixtures.write_text(json.dumps({url: {"path": str(value)} if isinstance(value, Path) else {"status": value} for url, value in urls.items()}))
        self.env["SYNC_XSH_OFFLINE_URLS"] = self.xsh_env["SYNC_XSH_OFFLINE_URLS"] = str(fixtures)

    def offer(self, urls: dict[str, Path | int]) -> None:
        self.urls.update(urls)
        self.serve(self.urls)

    def release_file(self, name: str, data: bytes) -> Path:
        path = self.root / "release" / name
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(data)
        return path

    def normalize(self, text: str) -> str:
        text = text.replace(str(self.root), "<root>").replace(": fixture status", ": Not Found")
        return re.sub(r"\b(nodejs|pnpm|agent-browser|command-code|cf)\.[0-9a-z_]{8}\b", r"\1.<stage>", text)

    def read_file(self, path: Path) -> bytes | None:
        return path.read_bytes() if os.access(path, os.R_OK) else None

    def tree(self):
        home = self.root / "home"
        skip = (".local/share/buildlib/cache", ".local/state/sync/dl-owned", ".local/state/sync/dl-owned.lock",
                ".local/state/sync/dl-owned.verified.json")
        entries = {}
        for relative, entry in xsh_prepared.tree(home, self.root, skip, read_file=self.read_file).items():
            kind, _, value = entry.partition(" ")
            name = self.normalize(relative)
            if kind == "link":
                entries[name] = (kind, self.normalize(value.replace(xsh_prepared.ROOT_TOKEN, str(self.root))))
            elif kind == "file":
                mode, _, content = value.partition(" ")
                if content.startswith("text:"):
                    body = content.removeprefix("text:").replace(xsh_prepared.ROOT_TOKEN, "<root>")
                    digest = hashlib.sha256(body.encode()).hexdigest()
                else:
                    digest = None if content == "unreadable" else content.removeprefix("sha256:")
                entries[name] = (kind, int(mode, 8), digest)
            else:
                entries[name] = (kind, int(value, 8))
        return entries

    def ownership(self):
        owned = self.root / "home/.local/state/sync/dl-owned"
        manifest = Path(str(owned) + ".verified.json")
        lines = sorted(self.normalize(line) for line in owned.read_text().splitlines()) if owned.exists() else None
        entries = None
        if manifest.exists():
            document = json.loads(manifest.read_text())
            for name, entry in document.get("entries", {}).items():
                entry["fingerprint"] = "current" if entry.get("fingerprint") == xsh_prepared.fingerprint(Path(name), entry.get("kind", "")) else "stale"
            entries = json.loads(self.normalize(json.dumps(document)))
        return lines, entries

    def step(self, executor: str, *args: str, status: int = 0, command: str = "tools") -> dict[str, Any]:
        self.log.write_text("")
        result = self.sync_with(executor, command, *args, "--json", status=status)
        lines = result.stdout.splitlines()
        return {"report": json.loads(self.normalize(lines[-1]))["tasks"], "stdout": [self.normalize(line) for line in lines[:-1]],
                "stderr": [self.normalize(line) for line in result.stderr.splitlines()],
                "log": [self.normalize(line) for line in self.log.read_text().splitlines()],
                "tree": self.tree(), "ownership": self.ownership()}

    def journey(self, steps: list[Step], prepare: Callable[[], object] | None = None, unordered: tuple[str, ...] = ()) -> list[dict[str, Any]]:
        """Run the steps on a fresh home, check each run's observation against the recorded one, and return them.

        A step is `(arguments, status)` or `(arguments, status, command)` or a callable that changes the home between runs.
        `unordered` names the observed lists whose order the executor does not fix; they are sorted.
        """
        self.reset_home()
        (self.root / "home/.local/bin").mkdir(parents=True, exist_ok=True)
        if prepare is not None:
            prepare()
        results = []
        for item in steps:
            if is_run(item):
                result = self.step("xsh", *item[0], status=item[1], command=item[2] if len(item) > 2 else "tools")
                for key in unordered:
                    result[key] = sorted(result[key])
                self.fixture.check(result)
                results.append(result)
            else:
                item()
        return results

    def refusal(self, args: tuple[str, ...], prepare: Callable[[], object] | None, detail: str, *, status: int = 1) -> dict[str, Any]:
        """One refused install: the report, progress, warnings, files and ownership match the recorded ones."""
        outcome = self.journey([(args, status)], prepare)[0]
        self.assertIn(detail, json.dumps(outcome["report"]) + "\n".join(outcome["stderr"]))
        self.assertEqual([path for path in outcome["tree"] if re.search(r"\.[0-9a-z_]{8}\b", path)], [])
        return outcome

    def pin_node(self, archive: Path):
        """Make the executor accept the test archive as the pinned Node.js release."""
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        shutil.rmtree(self.root / "tools/sync/__pycache__", ignore_errors=True)
        for name, text in self.pristine.items():
            replaced = text.replace(NODE_DIGESTS[self.target], digest)
            self.assertNotEqual(replaced, text, name)
            (self.root / "tools/sync" / name).write_text(replaced)

    def node_scripts(self, version: str, npm: str) -> dict[str, bytes]:
        return {"bin/node": FAKE_NODE.replace("@VERSION@", version).encode(), "bin/npm": FAKE_NPM.replace("@VERSION@", npm).encode(),
                "bin/npx": b"#!/bin/sh\nexit 0\n"}

    def node_archive(self, *, version: str | None = None, npm: str = "11.1.0", drop: tuple[str, ...] = (), raw: bytes | None = None,
                     replace: dict[str, bytes] | None = None) -> Path:
        scripts = {**self.node_scripts(version or self.node_version, npm), **(replace or {})}
        members: dict[str, bytes | None] = {"bin": None, "share": None, "share/doc": None, **scripts, "share/doc/README": b"readme\n"}
        archive = self.release_file(self.mirror_asset, raw if raw is not None else tar_bytes(
            {name: body for name, body in members.items() if name not in drop}, compression="xz", modes={"share": 0o775}))
        self.pin_node(archive)
        self.offer({f"{MIRROR}/{self.mirror_asset}": archive})
        return archive

    def node_home(self, release: str, *, link: str | None = "absolute", launchers: bool = True, npm: str = "10.0.0",
                  version: str = "26.13.0") -> Path:
        """A managed release directory as an earlier sync left it."""
        home = self.root / "home"
        directory = home / ".local/share/nodejs" / release
        for name, body in self.node_scripts(version, npm).items():
            (directory / name).parent.mkdir(parents=True, exist_ok=True)
            (directory / name).write_bytes(body)
            (directory / name).chmod(0o755)
        if link:
            (directory.parent / "current").symlink_to(directory if link == "absolute" else link)
        if launchers:
            for name in ("node", "npm", "npx"):
                (home / ".local/bin" / name).symlink_to(directory.parent / "current/bin" / name)
        return directory

    def release(self, which: str) -> str:
        return f"{self.node_version}-npm11.1.0-{self.target}" if which == "new" else f"26.13.0-npm10.0.0-{self.target}"

    def current_node(self) -> None:
        """The managed Node.js the npm tools need: already selected, so the nodejs task only verifies it."""
        self.node_home(self.release("new"), npm="11.1.0", version=self.node_version)

    def test_nodejs_install_repeat_heal_and_upgrade_match_python(self):
        self.node_archive()
        new = f".local/share/nodejs/{self.release('new')}"
        installed, current, healed = self.journey([(("nodejs",), 0), (("nodejs",), 0),
                                                   lambda: (self.root / "home/.local/bin/npx").unlink(), (("nodejs",), 0)])
        self.assertEqual([task["state"] for task in installed["report"] + current["report"] + healed["report"]],
                         ["applied", "current", "applied"])
        self.assertEqual(installed["stdout"], [f"↓ Downloading Node.js {self.node_version} ({self.target}) ...",
                                               f"✓ Installed <root>/home/.local/bin/node ({self.node_version}, npm 11.1.0)"])
        self.assertEqual(installed["tree"][new], ("dir", 0o700))
        self.assertEqual(installed["tree"][f"{new}/share"], ("dir", 0o755))
        self.assertEqual(installed["log"][1], "npm --version | <root>/home/.local/share/nodejs/.nodejs.<stage>/bin")
        self.assertEqual(current["stdout"], [f"· nodejs is current ({self.node_version}, npm 11.1.0 bundled)"])
        self.assertEqual(current["log"][0], f"npm --version | {NODE_PATH}")
        self.assertEqual(healed["tree"][".local/bin/npx"], ("link", "<root>/home/.local/share/nodejs/current/bin/npx"))
        self.assertIn(f"D\t<root>/home/.local/share/nodejs/{self.release('new')}", installed["ownership"][0])

        upgraded = self.journey([(("nodejs",), 0)], lambda: self.node_home(self.release("old")))[0]
        self.assertNotIn(f".local/share/nodejs/{self.release('old')}", upgraded["tree"])
        self.assertIn(new, upgraded["tree"])
        self.assertNotIn(self.release("old"), "\n".join(upgraded["ownership"][0]))

    def test_stale_node_releases_are_removed_when_the_selected_release_is_installed_or_current(self):
        self.node_archive()
        new = self.release("new")
        old = [f"{version}-npm10.0.0-{self.target}" for version in ("26.11.0", "26.12.0")]

        def stale():
            for release in old:
                self.node_home(release, link=None, launchers=False)

        def installed():
            self.node_home(f"26.13.0-npm10.0.0-{self.target}")
            stale()

        def current():
            self.node_home(new, npm="11.1.0", version=self.node_version)
            stale()

        listed = re.compile(r"\.local/share/nodejs/[0-9][^/]+")
        for name, prepare in (("upgrade", installed), ("current", current)):
            with self.subTest(case=name):
                self.reset_home()
                (self.root / "home/.local/bin").mkdir(parents=True, exist_ok=True)
                prepare()
                run = self.step("xsh", "nodejs")
                self.assertEqual(sorted(entry.rsplit("/", 1)[1] for entry in run["tree"] if listed.fullmatch(entry)), [new])
                self.assertEqual([task["state"] for task in run["report"]], ["applied"])
                self.assertEqual(self.step("xsh", "nodejs")["report"][0]["state"], "current")

    @unittest.skipIf(xsh_prepared.updating(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        name = "XshNodeToolsTests.test_nodejs_install_repeat_heal_and_upgrade_match_python.json"
        recorded = json.loads(self.fixture.reference(name).read_text())[0]
        directory = self.root / "corrupted"
        directory.mkdir()
        self.node_archive()

        recorded["tree"]["extra"] = "unexpected entry"
        (directory / self.fixture.path.name).write_text(json.dumps([recorded]))
        self.fixture = xsh_prepared.Fixture(self, self.root, directory)
        with self.assertRaisesRegex(self.failureException, "observation 1 of"):
            self.journey([(("nodejs",), 0)])

    def test_nodejs_heals_replaces_and_reuses_managed_layouts_like_python(self):
        self.node_archive()
        new = self.release("new")

        def relative():
            self.node_home(new, link=new, npm="11.1.0", version=self.node_version)

        def stale():
            (self.root / "home/.local/share/nodejs").mkdir(parents=True)
            (self.root / "home/.local/share/nodejs/current").symlink_to(self.root / "home/.local/share/nodejs/gone")

        def reuse():
            self.node_home(f"{self.node_version}-npm10.0.0-{self.target}", npm="10.5.0", version=self.node_version)

        healed = self.journey([(("nodejs",), 0)], relative)[0]
        self.assertIn("! Warning: healing Node.js current link", "\n".join(healed["stderr"]))
        self.assertIn("nodejs is current", "\n".join(healed["stdout"]))
        replaced = self.journey([(("nodejs",), 0)], stale)[0]
        self.assertIn("replacing stale Node.js current link", "\n".join(replaced["stderr"]))
        reused = self.journey([(("nodejs",), 0)], reuse)[0]
        self.assertNotIn("Downloading", "\n".join(reused["stdout"]))
        releases = [name for name in reused["tree"] if re.fullmatch(r"\.local/share/nodejs/[^/]+", name)]
        self.assertEqual(sorted(releases), [f".local/share/nodejs/{self.node_version}-npm10.5.0-{self.target}", ".local/share/nodejs/current"])

    def test_nodejs_refusals_match_python(self):
        url = f"{MIRROR}/{self.mirror_asset}"
        new, old = self.release("new"), self.release("old")
        shell = "#!/bin/sh\n"
        nodejs = self.root / "home/.local/share/nodejs"

        def archive(**options):
            return lambda: self.node_archive(**options)

        def wrong_bytes():
            served = self.node_archive()
            self.offer({url: self.release_file("other.tar.xz", served.read_bytes() + b"x")})

        def absent():
            self.node_archive()
            self.urls.pop(url)
            self.serve(self.urls)

        def unavailable():
            self.node_archive()
            self.offer({url: 404})

        def symlinked():
            self.node_archive()
            nodejs.parent.mkdir(parents=True, exist_ok=True)
            (self.root / "elsewhere").mkdir(exist_ok=True)
            nodejs.symlink_to(self.root / "elsewhere")

        def foreign_root():
            self.node_archive()
            nodejs.mkdir(parents=True)
            (nodejs / "stray").write_text("x")

        def file_root():
            self.node_archive()
            nodejs.parent.mkdir(parents=True, exist_ok=True)
            nodejs.write_text("x")

        def symlinked_release():
            self.node_archive()
            directory = self.node_home(new, npm="11.1.0", version=self.node_version, launchers=False)
            moved = self.root / "elsewhere-release"
            shutil.rmtree(moved, ignore_errors=True)
            directory.rename(moved)
            directory.symlink_to(moved)

        def outside(target):
            def prepare():
                self.node_archive()
                nodejs.mkdir(parents=True)
                (nodejs / "current").symlink_to(target)
            return prepare

        def foreign_launcher():
            self.node_archive()
            (self.root / "home/.local/bin/node").write_text("#!/bin/sh\n")

        def unmanaged_launcher():
            self.node_archive()
            (self.root / "home/.local/bin/npm").symlink_to(nodejs / "current/bin/npm")

        def mismatched_release():
            self.node_archive()
            self.node_home(old)
            self.node_home(new, link=None, launchers=False, npm="1.0.0", version="26.0.0")

        def not_a_release():
            self.node_archive()
            self.node_home(old)
            (nodejs / new).write_text("file")

        def unreadable_copy():
            self.node_archive()
            directory = self.node_home(f"{self.node_version}-npm10.0.0-{self.target}", npm="10.5.0", version=self.node_version)
            (directory / "secret").write_text("x")
            (directory / "secret").chmod(0)

        def unmanaged_after_current():
            self.node_archive()
            self.node_home(new, npm="11.1.0", version=self.node_version, launchers=False)
            (self.root / "home/.local/bin/node").symlink_to(self.root / "elsewhere")

        cases = (
            (wrong_bytes, "checksum mismatch"), (absent, "download failed"), (unavailable, "download failed"),
            (archive(raw=b"not an archive"), "could not be extracted"),
            (archive(drop=("bin/npm",)), "Node.js archive is missing node or npm"),
            (archive(drop=("bin/node",)), "Node.js archive is missing node or npm"),
            (archive(replace={"bin/node": f"{shell}echo 'libatomic.so.1 missing' >&2\nexit 3\n".encode()}),
             "Node.js does not start: libatomic.so.1 missing; install libatomic1"),
            (archive(replace={"bin/node": f"{shell}exit 3\n".encode()}), "Node.js does not start"),
            (archive(replace={"bin/node": f"{shell}echo first >&2\necho last >&2\nexit 3\n".encode()}), "Node.js does not start: last"),
            (archive(replace={"bin/npm": f"{shell}echo broken\n".encode()}), "working bundled npm"),
            (archive(version="26.13.9"), "does not match the requested version"),
            (symlinked, "is a symlink"), (foreign_root, "already exists outside dl management"),
            (file_root, "already exists outside dl management"), (symlinked_release, "already exists without a matching Node.js install"),
            (outside("/elsewhere"), "points outside its install directory"), (outside("../escape"), "points outside its install directory"),
            (foreign_launcher, "already exists outside dl management"), (unmanaged_launcher, "already exists outside dl management"),
            (mismatched_release, "already exists without a matching Node.js install"),
            (not_a_release, "already exists without a matching Node.js install"),
            (unreadable_copy, "could not stage the existing Node.js installation"),
            (unmanaged_after_current, "already exists outside dl management"),
        )
        for prepare, detail in cases:
            with self.subTest(detail=detail, case=getattr(prepare, "__name__", "archive")):
                self.assertEqual(self.refusal(("nodejs",), prepare, detail)["report"][0]["state"], "failed")


    def view(self, spec: str, version: str | None) -> None:
        path = self.fixtures / "view" / spec.replace("/", "_").replace("@", "_")
        if version is None:
            path.unlink(missing_ok=True)
        else:
            path.write_text(version + "\n")

    def flag(self, name: str, text: str = "") -> None:
        (self.fixtures / name).write_text(text)

    def unflag(self, name: str) -> None:
        (self.fixtures / name).unlink(missing_ok=True)

    NPM_TOOLS = (("cmd", "command-code", "command-code@latest", "no npm release found"),
                 ("cf", "cf", "cf@latest", "could not resolve the latest cf version"))

    def node_with_release(self, spec: str, version: str) -> None:
        self.current_node()
        self.view(spec, version)

    def test_npm_tools_install_repeat_and_upgrade_match_python(self):
        for tool, root, spec, _ in self.NPM_TOOLS:
            with self.subTest(tool=tool):
                installed, current, upgraded = self.journey([
                    ((tool,), 0), ((tool,), 0), functools.partial(self.view, spec, "2.1.0"), ((tool,), 0)],
                    functools.partial(self.node_with_release, spec, "2.0.0"))
                label = "Installing Command Code ..." if tool == "cmd" else "Installing Cloudflare cf ..."
                self.assertEqual([line for line in installed["stdout"] if "nodejs" not in line],
                                 [f"↓ {label}", f"✓ Installed <root>/home/.local/bin/{tool}" + (" (2.0.0)" if tool == "cf" else "")])
                self.assertEqual(current["stdout"][-1], f"· {tool} is current (2.0.0)")
                self.assertEqual(installed["tree"][f".local/share/{root}"], ("dir", 0o700))
                self.assertEqual(installed["tree"][f".local/bin/{tool}"], ("link", f"<root>/home/.local/share/{root}/bin/{tool}"))
                self.assertIn(f"D\t<root>/home/.local/share/{root}", installed["ownership"][0])
                self.assertEqual(upgraded["tree"][f".local/state/dl/{tool}"][0], "file")
                flags = " --ignore-scripts" if tool == "cf" else ""
                installs = [line for line in installed["log"] if line.startswith("npm install")]
                self.assertEqual(installs, [f"npm install --global{flags} --prefix <root>/home/.local/share/{root}.<stage> {root}@2.0.0 | {NODE_PATH}"])
                self.assertEqual([line for line in upgraded["log"] if line.startswith("npm install")],
                                 [f"npm install --global{flags} --prefix <root>/home/.local/share/{root} {root}@2.1.0 | {NODE_PATH}"])

    def test_npm_tools_refuse_or_keep_like_python(self):
        for tool, root, spec, no_release in self.NPM_TOOLS:
            self.npm_refusals(tool, root, spec, no_release)

    def npm_refusals(self, tool: str, root: str, spec: str, no_release: str) -> None:
        data = self.root / "home/.local/share" / root

        def ready(version: str | None = "2.0.0"):
            self.current_node()
            self.view(spec, version)

        def keeping(version: str | None):
            ready(version)
            (data / "bin").mkdir(parents=True)
            (data / "bin" / tool).write_text("#!/bin/sh\n")
            (self.root / "home/.local/bin" / tool).symlink_to(data / "bin" / tool)
            (self.root / "home/.local/state/dl").mkdir(parents=True)
            (self.root / "home/.local/state/dl" / tool).write_text("1.0.0\n")

        def flagged(name: str, text: str = ""):
            def prepare():
                ready()
                self.flag(name, text)
            return prepare

        def foreign():
            ready()
            (self.root / "home/.local/bin" / tool).write_text("#!/bin/sh\n")

        def link_without_state():
            ready()
            (self.root / "home/.local/bin" / tool).symlink_to(data / "bin" / tool)

        def stray_root():
            ready()
            data.mkdir(parents=True)

        def file_root():
            ready()
            data.parent.mkdir(parents=True, exist_ok=True)
            data.write_text("x")
            (self.root / "home/.local/state/dl").mkdir(parents=True)
            (self.root / "home/.local/state/dl" / tool).write_text("1.0.0\n")

        def elsewhere_link():
            ready()
            (self.root / "home/.local/bin" / tool).symlink_to(self.root / "elsewhere")
            (self.root / "home/.local/state/dl").mkdir(parents=True)
            (self.root / "home/.local/state/dl" / tool).write_text("1.0.0\n")

        def symlinked_root():
            ready()
            data.parent.mkdir(parents=True, exist_ok=True)
            data.symlink_to(self.root)
            (self.root / "home/.local/state/dl").mkdir(parents=True)
            (self.root / "home/.local/state/dl" / tool).write_text("1.0.0\n")

        refused = (
            (lambda: ready(None), no_release), (lambda: ready("not-a-version"), no_release), (lambda: ready("2.0"), no_release),
            (lambda: ready("v2.0.0"), no_release), (flagged("fail-install"), "npm install failed"),
            (flagged("no-bin"), "npm did not install"), (flagged("appear", str(data)), "appeared during install"),
            (foreign, "already exists outside dl management"), (link_without_state, "already exists outside dl management"),
            (stray_root, "already exists without dl install records"), (symlinked_root, "already exists without dl install records"),
            (file_root, "already exists without dl install records"), (elsewhere_link, "already exists outside dl management"),
        )
        for prepare, detail in refused:
            with self.subTest(tool=tool, detail=detail):
                self.unflag("fail-install"), self.unflag("no-bin"), self.unflag("appear")
                outcome = self.refusal((tool,), prepare, detail)
                self.assertEqual(outcome["report"][-1]["state"], "failed")
        with self.subTest(tool=tool, kept="no release"):
            self.unflag("fail-install")
            outcome = self.refusal((tool,), lambda: keeping(None), f"Warning: keeping installed {tool} ({no_release}; will retry next run)")
            self.assertEqual(outcome["tree"][f".local/state/dl/{tool}"][0], "file")
        with self.subTest(tool=tool, kept="npm failed"):
            def failing():
                keeping("3.0.0")
                self.flag("fail-install")
            self.refusal((tool,), failing, f"Warning: keeping installed {tool} (npm install failed; will retry next run)")
            self.unflag("fail-install")


    def pnpm(self, tag: str = "v10.1.0", *, version: str | None = None, raw: bytes | None = None, members: dict[str, bytes | None] | None = None,
             digest: str | None = None, metadata: object = None, serve_metadata: bool = True) -> Path:
        """Serve a pnpm release and its latest-release metadata."""
        asset = PNPM_ASSETS[self.target]
        script = f"#!/bin/sh\nprintf 'pnpm %s\\n' \"$*\" >> \"$FAKE_LOG\"\necho {version or tag[1:]}\n".encode()
        archive = self.release_file(asset, raw if raw is not None else tar_bytes(
            members if members is not None else {"pnpm": script, "LICENSE": b"license\n"}, compression="gz", executable=("pnpm",)))
        document = metadata if metadata is not None else {"tag_name": tag, "assets": [
            {"name": "pnpm-other.tar.gz", "digest": "sha256:" + "0" * 64},
            {"name": asset, "digest": digest or "sha256:" + hashlib.sha256(archive.read_bytes()).hexdigest()}]}
        listing = self.release_file("pnpm-latest.json", document if isinstance(document, bytes) else json.dumps(document).encode())
        self.offer({f"https://github.com/pnpm/pnpm/releases/download/{tag}/{asset}": archive})
        if serve_metadata:
            self.offer({PNPM_API: listing})
        return archive

    @unittest.skipUnless(sys.platform == "linux", "requires Linux set-group-ID inheritance")
    def test_release_directories_keep_the_set_group_id_bit_their_home_passes_down_like_python(self):
        """On an adduser home (2755) every Node.js and pnpm directory keeps the inherited bit, so modes and fingerprints match."""
        self.setgid_home()
        self.node_archive()
        self.pnpm()
        tree = self.journey([(("nodejs", "pnpm"), 0)], self.pnpm)[0]["tree"]
        released = [name for name in tree if name.startswith((".local/share/nodejs/", ".local/share/pnpm-native/")) and tree[name][0] == "dir"]
        self.assertTrue(any(name.endswith("/share") for name in released), released)
        home = self.root / "home"
        bits = {name: oct(stat.S_IMODE((home / name).stat().st_mode)) for name in released}
        self.fixture.check(bits)
        self.assertEqual({name: mode for name, mode in bits.items() if not int(mode, 8) & stat.S_ISGID}, {})

    def legacy_pnpm(self, *, extra: bool = False, linked: bool = False) -> None:
        home = self.root / "home"
        legacy = home / ".local/share/pnpm-npm"
        if linked:
            (legacy / "lib/node_modules").mkdir(parents=True)
            (self.root / "linked-pnpm").mkdir(exist_ok=True)
            (legacy / "lib/node_modules/pnpm").symlink_to(self.root / "linked-pnpm")
        else:
            (legacy / "lib/node_modules/pnpm").mkdir(parents=True)
        (legacy / "bin").mkdir()
        (legacy / "bin/pnpm").symlink_to("../lib/node_modules/pnpm/bin/pnpm.js")
        (home / ".local/bin/pnpm").symlink_to(legacy / "bin/pnpm")
        if extra:
            (legacy / "stray").write_text("x")

    def test_pnpm_install_repeat_upgrade_and_npm_retirement_match_python(self):
        asset = PNPM_ASSETS[self.target]
        self.pnpm()
        installed, current, upgraded = self.journey([(("pnpm",), 0), (("pnpm",), 0), lambda: self.pnpm("v10.2.0"), (("pnpm",), 0)], self.pnpm)
        self.assertEqual([line for line in installed["stdout"]], [f"↓ Downloading pnpm 10.1.0 ({asset}) ...", "✓ Installed pnpm 10.1.0 (v10.1.0)"])
        self.assertEqual(current["stdout"], ["· pnpm is current (10.1.0)"])
        self.assertEqual(upgraded["stdout"][-1], "✓ Installed pnpm 10.2.0 (v10.2.0)")
        self.assertEqual(installed["tree"][".local/bin/pnpm"], ("link", "<root>/home/.local/share/pnpm-native/bin/pnpm"))
        self.assertEqual(installed["tree"][".local/share/pnpm-native/bin/pnpm"][0], "link")
        release = next(name for name in installed["tree"] if re.fullmatch(r"\.local/share/pnpm-native/releases/v10\.1\.0-[0-9a-f]{12}", name))
        self.assertEqual(installed["tree"][release], ("dir", 0o755))
        self.assertEqual(installed["tree"][f"{release}/pnpm"][1], 0o755)
        self.assertEqual(installed["tree"][".local/state/dl/pnpm"][0], "file")
        retired = self.journey([(("pnpm",), 0)], lambda: (self.pnpm(), self.legacy_pnpm()))[0]
        self.assertEqual(retired["stdout"][-2:], ["✓ Removed the previous npm install at <root>/home/.local/share/pnpm-npm",
                                                  "✓ Installed pnpm 10.1.0 (v10.1.0)"])
        self.assertNotIn(".local/share/pnpm-npm", retired["tree"])
        kept = self.journey([(("pnpm",), 0)], lambda: (self.pnpm(), self.legacy_pnpm(extra=True)))[0]
        self.assertIn("Warning: leaving <root>/home/.local/share/pnpm-npm; it holds files the npm install did not create", "\n".join(kept["stderr"]))
        self.assertIn(".local/share/pnpm-npm/stray", kept["tree"])

    def test_legacy_layouts_reached_through_symlinks_match_python(self):
        retired = self.journey([(("pnpm",), 0)], lambda: (self.pnpm(), self.legacy_pnpm(linked=True)))[0]
        self.assertIn("pnpm-npm", json.dumps(retired["stdout"]) + json.dumps(sorted(retired["tree"])))
        self.journey([(("agent-browser",), 0)], lambda: (self.browser(), self.legacy_browser(linked=True)))
        self.journey([(("dsh",), 1)], lambda: (self.dsh_ready(), self.dsh_installed(), self.legacy_dsh(linked=True)))

    def test_pnpm_metadata_from_the_environment_matches_python(self):
        self.pnpm(serve_metadata=False)
        asset = PNPM_ASSETS[self.target]
        digest = hashlib.sha256((self.root / "release" / asset).read_bytes()).hexdigest()
        document = json.dumps({"tag_name": "v10.1.0", "assets": [{"name": asset, "digest": f"sha256:{digest}"}]})
        for value, detail in ((document, "Installed pnpm 10.1.0"), ("", "invalid pnpm release metadata"), ("{", "invalid pnpm release metadata")):
            with self.subTest(value=value[:8]):
                for env in (self.env, self.xsh_env):
                    env["USR_PNPM_RELEASE_METADATA"] = value
                outcome = self.journey([(("pnpm",), 0 if "Installed" in detail else 1)])[0]
                self.assertIn(detail, "\n".join(outcome["stdout"] + outcome["stderr"]) + json.dumps(outcome["report"]))
        for env in (self.env, self.xsh_env):
            del env["USR_PNPM_RELEASE_METADATA"]

    def test_pnpm_sends_the_github_token_to_the_metadata_api_only(self):
        asset = PNPM_ASSETS[self.target]
        self.pnpm()
        fixtures = json.loads((self.root / "urls.json").read_text())
        fixtures[PNPM_API]["authorization"] = "Bearer tok-a"
        fixtures[f"https://github.com/pnpm/pnpm/releases/download/v10.1.0/{asset}"]["authorization"] = ""
        (self.root / "urls.json").write_text(json.dumps(fixtures))
        self.reset_home()
        (self.root / "home/.local/bin").mkdir(parents=True)
        self.xsh_env["GITHUB_TOKEN"] = "tok-a"
        installed = self.sync_with("xsh", "tools", "pnpm", "--json")
        self.assertIn("Installed pnpm 10.1.0", installed.stdout)
        self.reset_home()
        (self.root / "home/.local/bin").mkdir(parents=True)
        del self.xsh_env["GITHUB_TOKEN"]
        refused = self.sync_with("xsh", "tools", "pnpm", "--json", status=1)
        self.assertIn("cannot fetch pnpm release metadata: HTTP Error 401: Unauthorized", refused.stdout + refused.stderr)

    def test_pnpm_refusals_match_python(self):
        asset = PNPM_ASSETS[self.target]
        home = self.root / "home"
        root = home / ".local/share/pnpm-native"
        launcher = home / ".local/bin/pnpm"
        url = f"https://github.com/pnpm/pnpm/releases/download/v10.1.0/{asset}"
        good = {"name": asset, "digest": "sha256:" + "a" * 64}

        def serve(**options):
            return lambda: self.pnpm(**options)

        def metadata(document, **options):
            return lambda: self.pnpm(metadata=document, **options)

        def unserved():
            self.pnpm()
            self.urls.pop(PNPM_API)
            self.serve(self.urls)

        def unavailable():
            self.pnpm()
            self.offer({PNPM_API: 404})

        def no_download():
            self.pnpm()
            self.urls.pop(url)
            self.serve(self.urls)

        def with_records(prepare):
            def run():
                self.pnpm()
                (home / ".local/state/dl").mkdir(parents=True)
                (home / ".local/state/dl/pnpm").write_text("v0.0.1:" + "0" * 64 + "\n")
                prepare()
            return run

        def foreign_file():
            self.pnpm()
            launcher.write_text("#!/bin/sh\n")

        def foreign_link():
            self.pnpm()
            launcher.symlink_to(self.root / "elsewhere")

        def stray_root():
            self.pnpm()
            root.mkdir(parents=True)

        def symlinked_root():
            self.pnpm()
            root.parent.mkdir(parents=True, exist_ok=True)
            root.symlink_to(self.root)

        def file_root():
            self.pnpm()
            root.parent.mkdir(parents=True, exist_ok=True)
            root.write_text("x")

        def releases_file():
            root.mkdir(parents=True)
            (root / "releases").write_text("x")

        def releases_link():
            root.mkdir(parents=True)
            (root / "releases").symlink_to(self.root)

        def release_dir_exists():
            digest = hashlib.sha256((self.root / "release" / asset).read_bytes()).hexdigest()[:12]
            (root / "releases" / f"v10.1.0-{digest}").mkdir(parents=True)

        def keeping(**options):
            def run():
                self.pnpm(**options)
                launcher.write_text("#!/bin/sh\n")
                launcher.chmod(0o644)
            return run

        refused = (
            (unserved, "cannot fetch pnpm release metadata: <urlopen error offline fixture has no"),
            (unavailable, "cannot fetch pnpm release metadata: HTTP Error 404: Not Found"),
            (metadata(b"not json"), "invalid pnpm release metadata"), (metadata([]), "invalid pnpm release metadata"),
            (metadata({"assets": []}), "invalid pnpm release metadata"), (metadata({"tag_name": 5, "assets": []}), "invalid pnpm release metadata"),
            (metadata({"tag_name": "10.1.0", "assets": []}), "invalid pnpm release metadata"),
            (metadata({"tag_name": "v10.1", "assets": []}), "invalid pnpm release metadata"),
            (metadata({"tag_name": "v10.1.0-rc.1", "assets": []}), "invalid pnpm release metadata"),
            (metadata({"tag_name": "v10.1.0"}), "invalid pnpm release metadata"),
            (metadata({"tag_name": "v10.1.0", "assets": {"x": 1}}), "invalid pnpm release metadata"),
            (metadata({"tag_name": "v10.1.0", "assets": ["text"]}), "invalid pnpm release metadata"),
            (metadata({"tag_name": "v10.1.0", "assets": [{"digest": "x"}]}), "invalid pnpm release metadata"),
            (metadata({"tag_name": "v10.1.0", "assets": [{"name": asset, "digest": 5}]}), "invalid pnpm release metadata"),
            (metadata({"tag_name": "v10.1.0", "assets": []}), f"no {asset} in pnpm v10.1.0"),
            (metadata({"tag_name": "v10.1.0", "assets": [{"name": asset}]}), "has no usable SHA-256"),
            (metadata({"tag_name": "v10.1.0", "assets": [{"name": asset, "digest": None}]}), "has no usable SHA-256"),
            (metadata({"tag_name": "v10.1.0", "assets": [{"name": asset, "digest": "md5:" + "a" * 64}]}), "has no usable SHA-256"),
            (metadata({"tag_name": "v10.1.0", "assets": [{"name": asset, "digest": "sha256:" + "a" * 63}]}), "has no usable SHA-256"),
            (metadata({"tag_name": "v10.1.0", "assets": [{"name": asset, "digest": "sha256:" + "A" * 64}]}), "has no usable SHA-256"),
            (metadata({"tag_name": "v10.1.0", "assets": [{"name": asset, "digest": "a" * 64}]}), "has no usable SHA-256"),
            (no_download, "download failed"), (metadata({"tag_name": "v10.1.0", "assets": [good]}), "checksum mismatch"),
            (serve(raw=b"not an archive"), "could not be extracted"),
            (serve(members={"README": b"x"}), "does not contain a pnpm binary"),
            (serve(members={"pnpm": None}), "does not contain a pnpm binary"),
            (serve(version="10.0.9"), "does not report version 10.1.0"),
            (serve(members={"pnpm": b"#!/bin/sh\nexit 4\n"}), "does not report version 10.1.0"),
            (foreign_file, "already exists outside dl management"), (foreign_link, "already exists outside dl management"),
            (stray_root, "already exists without dl install records"), (symlinked_root, "already exists without dl install records"),
            (file_root, "already exists without dl install records"),
            (with_records(symlinked_root), "already exists without dl install records"),
            (with_records(file_root), "already exists without dl install records"),
            (serve(members={"pnpm": b"#!/bin/sh\necho 10.1.0\nexit 4\n"}), "does not report version 10.1.0"),
            (with_records(releases_file), "is not a directory"), (with_records(releases_link), "is not a directory"),
            (with_records(release_dir_exists), "already exists; refusing to overwrite it"),
        )
        for prepare, detail in refused:
            with self.subTest(detail=detail, case=getattr(prepare, "__name__", "serve")):
                self.assertEqual(self.refusal(("pnpm",), prepare, detail)["report"][-1]["state"], "failed")
        for options, detail in (({"metadata": b"not json"}, "invalid pnpm release metadata"),
                                ({"metadata": {"tag_name": "v10.1.0", "assets": []}}, f"no {asset} in pnpm v10.1.0")):
            with self.subTest(keeps=detail):
                outcome = self.refusal(("pnpm",), keeping(**options), f"Warning: keeping installed pnpm ({detail}")
                self.assertEqual(outcome["tree"][".local/bin/pnpm"], ("file", 0o644, hashlib.sha256(b"#!/bin/sh\n").hexdigest()))

    @unittest.skipUnless(sys.platform == "darwin", "codesign is a macOS step")
    def test_pnpm_codesign_failure_matches_python(self):
        self._script("bin/codesign", "#!/bin/sh\nexit 1\n")
        self.pnpm()
        outcome = self.refusal(("pnpm",), self.pnpm, "InstallError: command failed (1): codesign -fs - <root>/home/.local/share/.pnpm.<stage>/payload/pnpm")
        self.assertEqual(outcome["tree"].get(".local/state/dl/pnpm"), None)


    def skills_tgz(self, *, drop: tuple[str, ...] = (), extra: tuple[tuple[str, str, object], ...] = ()) -> bytes:
        """An npm package tarball: skills under skill-data and skills, plus members sync must never extract."""
        entries: list[tuple[str, str, object]] = [("package", "dir", None), ("package/package.json", "file", b"{}"),
                                                  ("package/bin", "dir", None), ("package/bin/agent-browser.js", "file", b"run(1)\n"),
                                                  ("package/skill-data", "dir", None), ("package/skills", "dir", None),
                                                  ("package/skills/extra", "dir", None), ("package/skills/extra/doc.md", "file", b"extra\n")]
        for name in SKILLS:
            if name not in drop:
                entries += [(f"package/skill-data/{name}", "dir", None), (f"package/skill-data/{name}/SKILL.md", "file", f"name: {name}\n".encode()),
                            (f"package/skill-data/{name}/refs", "dir", None), (f"package/skill-data/{name}/refs/a.md", "file", b"a\n")]
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode="w") as bundle:
            for name, kind, payload in [*entries, *extra]:
                info = tarfile.TarInfo(name)
                if kind == "dir":
                    info.type, info.mode = tarfile.DIRTYPE, 0o755
                    bundle.addfile(info)
                elif kind == "file":
                    data = payload if isinstance(payload, bytes) else b""
                    info.size, info.mode = len(data), 0o644
                    bundle.addfile(info, io.BytesIO(data))
                else:
                    info.type = tarfile.SYMTYPE if kind == "symlink" else tarfile.LNKTYPE
                    info.linkname = str(payload)
                    bundle.addfile(info)
        return gzip.compress(stream.getvalue(), mtime=0)

    def browser(self, tag: str = "v0.50.0", *, version: str | None = None, script: str | None = None, tgz: bytes | None = None,
                release: object = None, package: object = None, digest: str | None = None, integrity: str | None = None) -> Path:
        """Serve an agent-browser release, its npm package metadata and its npm tarball."""
        asset = BROWSER_ASSETS[self.target]
        number = tag[1:]
        body = (script or ("#!/bin/sh\nprintf 'agent-browser %s | %s\\n' \"$*\" \"${AGENT_BROWSER_SKILLS_DIR:-}\" >> \"$FAKE_LOG\"\n"
                           f"case \"$1\" in\n  --version) echo 'agent-browser {version or number}' ;;\n"
                           "  skills) [ ! -f \"$AGENT_BROWSER_SKILLS_DIR/$3/SKILL.md\" ] || printf -- '---\\nname: %s\\n---\\n' \"$3\" ;;\nesac\n")).encode()
        binary = self.release_file(f"{asset}-{tag}", body)
        tarball = self.release_file(f"agent-browser-{number}.tgz", tgz if tgz is not None else self.skills_tgz())
        url = f"https://registry.npmjs.org/agent-browser/-/agent-browser-{number}.tgz"
        latest = {"tag_name": tag, "assets": [{"name": "agent-browser-other", "digest": "sha256:" + "0" * 64},
                                             {"name": asset, "digest": digest or "sha256:" + hashlib.sha256(body).hexdigest()}]}
        sri = integrity or "sha512-" + base64.b64encode(hashlib.sha512(tarball.read_bytes()).digest()).decode()
        metadata = {"version": number, "dist": {"tarball": url, "integrity": sri}}
        for name, document in (("latest.json", release if release is not None else latest), ("package.json", package if package is not None else metadata)):
            self.release_file(f"browser-{name}", document if isinstance(document, bytes) else json.dumps(document).encode())
        self.offer({BROWSER_API: self.root / "release/browser-latest.json",
                    f"https://github.com/vercel-labs/agent-browser/releases/download/{tag}/{asset}": binary,
                    f"https://registry.npmjs.org/agent-browser/{number}": self.root / "release/browser-package.json", url: tarball})
        return binary

    def legacy_browser(self, *, extra: bool = False, linked: bool = False) -> None:
        home = self.root / "home"
        legacy = home / ".local/share/agent-browser"
        if linked:
            (legacy / "lib").mkdir(parents=True)
            (self.root / "linked-modules").mkdir(exist_ok=True)
            (legacy / "lib/node_modules").symlink_to(self.root / "linked-modules")
        else:
            (legacy / "lib/node_modules").mkdir(parents=True)
        (legacy / "bin").mkdir()
        (home / ".local/bin/agent-browser").symlink_to(legacy / "bin/agent-browser")
        (home / ".local/state/dl").mkdir(parents=True, exist_ok=True)
        (home / ".local/state/dl/agent-browser").write_text("legacy\n")
        if extra:
            (legacy / "stray").write_text("x")

    def test_agent_browser_install_repeat_upgrade_and_npm_retirement_match_python(self):
        asset = BROWSER_ASSETS[self.target]
        installed, current, upgraded = self.journey([(("agent-browser",), 0), (("agent-browser",), 0), lambda: self.browser("v0.51.0"),
                                                     (("agent-browser",), 0)], self.browser)
        self.assertEqual(installed["stdout"], [f"↓ Downloading agent-browser v0.50.0 ({asset}) ...", "✓ Installed agent-browser v0.50.0 with verified skills"])
        self.assertEqual(current["stdout"], ["· agent-browser is current (v0.50.0, with skills)"])
        self.assertEqual(upgraded["stdout"][-1], "✓ Installed agent-browser v0.51.0 with verified skills")
        release = next(name for name in installed["tree"] if re.fullmatch(r"\.local/share/agent-browser-native/releases/v0\.50\.0-[0-9a-f]{12}", name))
        self.assertEqual(installed["tree"][release], ("dir", 0o700))
        self.assertEqual(installed["tree"][f"{release}/skill-data/core/refs/a.md"][:2], ("file", 0o644))
        self.assertNotIn(f"{release}/bin/agent-browser.js", installed["tree"])
        self.assertIn(f"{release}/skills/extra/doc.md", installed["tree"])
        self.assertEqual(installed["tree"][".local/share/agent-browser-native/current"], ("link", f"<root>/home/{release}"))
        self.assertEqual(installed["tree"][".local/bin/agent-browser"], ("link", "<root>/home/.local/share/agent-browser-native/current/bin/agent-browser"))
        self.assertTrue(any(line.startswith("agent-browser skills get core | <root>/home/.local/share/agent-browser-native/releases/.agent-browser.<stage>/skill-data")
                            for line in installed["log"]))
        retired = self.journey([(("agent-browser",), 0)], lambda: (self.browser(), self.legacy_browser()))[0]
        self.assertIn("✓ Removed the previous npm install at <root>/home/.local/share/agent-browser", retired["stdout"])
        self.assertNotIn(".local/share/agent-browser", retired["tree"])
        kept = self.journey([(("agent-browser",), 0)], lambda: (self.browser(), self.legacy_browser(extra=True)))[0]
        self.assertIn("Warning: leaving <root>/home/.local/share/agent-browser; it holds files the npm install did not create", "\n".join(kept["stderr"]))

    def test_old_native_releases_are_pruned_to_the_current_and_one_previous(self):
        for tool, serve, root, versions in (("pnpm", self.pnpm, "pnpm-native", ("v10.1.0", "v10.2.0", "v10.3.0")),
                                            ("agent-browser", self.browser, "agent-browser-native", ("v0.50.0", "v0.51.0", "v0.52.0"))):
            with self.subTest(tool=tool):
                self.reset_home()
                (self.root / "home/.local/bin").mkdir(parents=True, exist_ok=True)
                listed = re.compile(rf"\.local/share/{root}/releases/(v[0-9.]+)-[0-9a-f]{{12}}")
                runs = []
                for version in versions:
                    serve(version)
                    runs.append(self.step("xsh", tool))
                for run, expected in zip(runs, (versions[:1], versions[:2], versions[1:])):
                    found = sorted(match[1] for name in run["tree"] if (match := listed.fullmatch(name)))
                    self.assertEqual(found, sorted(expected))
                self.assertNotIn(f"{versions[0]}-", "\n".join(runs[2]["ownership"][0]))

    def test_agent_browser_refusals_match_python(self):
        asset = BROWSER_ASSETS[self.target]
        home = self.root / "home"
        native = home / ".local/share/agent-browser-native"
        launcher = home / ".local/bin/agent-browser"
        number = "0.50.0"
        url = f"https://github.com/vercel-labs/agent-browser/releases/download/v{number}/{asset}"
        package_url = f"https://registry.npmjs.org/agent-browser/-/agent-browser-{number}.tgz"
        metadata_url = f"https://registry.npmjs.org/agent-browser/{number}"
        entry = {"name": asset, "digest": "sha256:" + "a" * 64}
        tampered = b"x" * 3

        def serve(*args, **options):
            return lambda: self.browser(*args, **options)

        def release(document):
            return serve(release=document)

        def package(document):
            return serve(package=document)

        def without(*urls):
            def prepare():
                self.browser()
                for item in urls:
                    self.urls.pop(item)
                self.serve(self.urls)
            return prepare

        def status(target, code):
            def prepare():
                self.browser()
                self.offer({target: code})
            return prepare

        def with_state(prepare, state="v0.0.1:" + "0" * 64):
            def run():
                self.browser()
                (home / ".local/state/dl").mkdir(parents=True)
                (home / ".local/state/dl/agent-browser").write_text(state + "\n")
                prepare()
            return run

        def launcher_file():
            self.browser()
            launcher.write_text("#!/bin/sh\n")

        def launcher_elsewhere():
            launcher.symlink_to(self.root / "elsewhere")

        def launcher_directory():
            launcher.mkdir()

        def launcher_regular():
            launcher.write_text("#!/bin/sh\n")

        def home_symlink():
            native.parent.mkdir(parents=True, exist_ok=True)
            native.symlink_to(self.root)

        def home_stray():
            native.mkdir(parents=True)

        def home_file():
            native.parent.mkdir(parents=True, exist_ok=True)
            native.write_text("x")

        def home_stray_unrecorded():
            self.browser()
            native.mkdir(parents=True)

        def current_directory():
            (native / "current").mkdir(parents=True)

        def releases_file():
            native.mkdir(parents=True)
            (native / "releases").write_text("x")

        def releases_link():
            native.mkdir(parents=True)
            (native / "releases").symlink_to(self.root)

        def release_dir():
            digest = hashlib.sha256((self.root / "release" / f"{asset}-v{number}").read_bytes()).hexdigest()[:12]
            (native / "releases" / f"v{number}-{digest}").mkdir(parents=True)

        def keeping(**options):
            def run():
                self.browser(**options)
                launcher.write_text("#!/bin/sh\n")
                launcher.chmod(0o644)
                (home / ".local/state/dl").mkdir(parents=True)
                (home / ".local/state/dl/agent-browser").write_text("v0.0.1:" + "0" * 64 + "\n")
            return run

        missing = f"no {asset} in the latest release"
        usable = f"the latest release has no usable SHA-256 for {asset}"
        integrity = "sha512-" + base64.b64encode(hashlib.sha512(self.skills_tgz()).digest()).decode()
        refused = (
            (without("https://api.github.com/repos/vercel-labs/agent-browser/releases/latest"), missing),
            (status("https://api.github.com/repos/vercel-labs/agent-browser/releases/latest", 404), missing),
            (release(b"not json"), missing), (release([]), missing), (release({"assets": []}), missing),
            (release({"tag_name": "v0.50.0"}), missing), (release({"tag_name": "v0.50.0", "assets": []}), missing),
            (release({"tag_name": "v0.50.0", "assets": [5]}), missing), (release({"tag_name": "v0.50.0", "assets": [{"digest": "x"}]}), missing),
            (release({"tag_name": "v0.50.0", "assets": [{"name": asset, "digest": 7}]}), "AttributeError: 'int' object has no attribute 'partition'"),
            (release({"tag_name": "v0.50.0", "assets": [{"name": asset}]}), usable),
            (release({"tag_name": "v0.50.0", "assets": [{"name": asset, "digest": "sha1:" + "a" * 64}]}), usable),
            (release({"tag_name": "v0.50.0", "assets": [{"name": asset, "digest": "sha256:" + "a" * 65}]}), usable),
            (release({"tag_name": "0.50.0", "assets": [entry]}), usable), (release({"tag_name": "v0.50", "assets": [entry]}), usable),
            (release({"tag_name": 5, "assets": [entry]}), "TypeError: expected string or bytes-like object, got 'int'"),
            (release({"tag_name": "v0.42.9", "assets": [entry]}), "latest release v0.42.9 is older than the required v0.43.0"),
            (release({"tag_name": "v0.9.99", "assets": [entry]}), "older than the required v0.43.0"),
            (without(url), "download failed"), (serve(digest="sha256:" + "b" * 64), "checksum mismatch"),
            (serve(version="0.49.0"), f"{asset} does not report version {number}"),
            (serve(script="#!/bin/sh\nexit 3\n"), f"{asset} does not report version {number}"),
            (without(metadata_url), "no trustworthy skill bundle for v0.50.0"), (package(b"not json"), "no trustworthy skill bundle"),
            (package([]), "no trustworthy skill bundle"), (package({"version": number}), "no trustworthy skill bundle"),
            (package({"version": "0.49.0", "dist": {"tarball": package_url, "integrity": integrity}}), "no trustworthy skill bundle"),
            (package({"version": number, "dist": {"tarball": package_url + "x", "integrity": integrity}}), "no trustworthy skill bundle"),
            (package({"version": number, "dist": {"tarball": package_url}}), "no trustworthy skill bundle"),
            (package({"version": number, "dist": {"tarball": package_url, "integrity": 5}}), "no trustworthy skill bundle"),
            (serve(integrity="sha256-" + integrity[7:]), "no trustworthy skill bundle"),
            (serve(integrity=integrity[:-4]), "no trustworthy skill bundle"), (serve(integrity=integrity[:-3] + "="), "no trustworthy skill bundle"),
            (serve(integrity="sha512-" + base64.b64encode(b"short").decode()), "no trustworthy skill bundle"),
            (serve(integrity="sha512-" + "!" * 88), "no trustworthy skill bundle"),
            (without(package_url), "v0.50.0 skill bundle download failed"),
            (serve(tgz=tampered, integrity=integrity), "skill bundle checksum mismatch"),
            (serve(tgz=b"x" * 10, integrity="sha512-" + base64.b64encode(hashlib.sha512(b"x" * 10).digest()).decode()), "skill bundle is invalid"),
            (serve(tgz=self.skills_tgz(drop=("webmcp-gen",))), "skill bundle is invalid"),
            (serve(tgz=self.skills_tgz(extra=(("package/skill-data/core/link", "symlink", "SKILL.md"),))), "skill bundle is invalid"),
            (serve(tgz=self.skills_tgz(extra=(("package/skill-data/core/hard", "hardlink", "package/skill-data/core/SKILL.md"),))), "skill bundle is invalid"),
            (serve(tgz=self.skills_tgz(extra=(("package/../evil", "file", b"x"),))), "skill bundle is invalid"),
            (serve(tgz=self.skills_tgz(extra=(("/abs/evil", "file", b"x"),))), "skill bundle is invalid"),
            (serve(tgz=self.skills_tgz(extra=(("package/skills/big", "file", b"x" * 2097153),))), "skill bundle is invalid"),
            (serve(tgz=self.skills_tgz(extra=tuple((f"package/skills/many/{index}", "file", b"") for index in range(500)))), "skill bundle is invalid"),
            (serve(tgz=self.skills_tgz(extra=tuple((f"package/skills/bulk/{index}", "file", b"x" * 2097152) for index in range(8)))), "skill bundle is invalid"),
            (serve(tgz=self.skills_tgz(extra=(("package/skills/short", "file", b"x"), ("package/skills", "file", b"")))), "skill bundle is invalid"),
            (serve(script="#!/bin/sh\ncase \"$1\" in --version) echo 'agent-browser 0.50.0'; exit 3 ;; esac\n"), f"{asset} does not report version {number}"),
            (serve(script="#!/bin/sh\ncase \"$1\" in --version) echo 'agent-browser 0.50.0' ;; skills) echo \"name: $3\"; exit 5 ;; esac\n"),
             "does not load core from its bundle"),
            (serve(script="#!/bin/sh\ncase \"$1\" in --version) echo 'agent-browser 0.50.0' ;; esac\n"), "does not load core from its bundle"),
            (serve(script=("#!/bin/sh\ncase \"$1\" in --version) echo 'agent-browser 0.50.0' ;; skills) "
                           "[ \"$3\" = webmcp-gen ] || echo \"name: $3\" ;; esac\n")), "does not load webmcp-gen from its bundle"),
            (launcher_file, "already exists outside dl management"),
            (with_state(launcher_elsewhere), "is not a recognized managed link"), (with_state(launcher_directory), "is not a managed file"),
            (with_state(home_symlink), "already exists outside dl management"), (with_state(home_file), "already exists outside dl management"),
            (home_stray_unrecorded, "already exists outside dl management"),
            (with_state(current_directory), "is not a managed link"),
            (with_state(releases_file), "is not a directory"), (with_state(releases_link), "is not a directory"),
            (with_state(release_dir), "already exists; refusing to overwrite it"),
        )
        for prepare, detail in refused:
            with self.subTest(detail=detail, case=getattr(prepare, "__name__", "serve")):
                self.assertEqual(self.refusal(("agent-browser",), prepare, detail)["report"][-1]["state"], "failed")
        with self.subTest(case="regular launcher"):
            outcome = self.journey([(("agent-browser",), 0)], with_state(launcher_regular))[0]
            self.assertEqual(outcome["tree"][".local/bin/agent-browser"][0], "link")
        for options, detail in (({"release": b"not json"}, missing), ({"release": {"tag_name": "v0.42.0", "assets": [entry]}}, "latest release v0.42.0 is older than the required v0.43.0")):
            with self.subTest(keeps=detail):
                outcome = self.refusal(("agent-browser",), keeping(**options), f"Warning: keeping installed agent-browser ({detail}")
                self.assertEqual(outcome["tree"][".local/bin/agent-browser"][0], "file")

    @unittest.skipUnless(sys.platform == "darwin", "codesign is a macOS step")
    def test_agent_browser_codesign_failure_matches_python(self):
        self._script("bin/codesign", "#!/bin/sh\nexit 1\n")
        self.refusal(("agent-browser",), self.browser, "InstallError: command failed (1): codesign -fs - <root>/home/.local/share/agent-browser-native/releases/.agent-browser.<stage>/bin/agent-browser")

    DSH_VIEW = "@deepseek-ai/dsh@next"
    TUI_VIEW = "@deepseek-harness-tui/dsh-tui"

    def dsh_ready(self, dsh: str | None = "1.0.0", tui: str | None = "2.0.0", patch: bytes | None = PATCH) -> None:
        """The managed Node.js, a pnpm on the PATH, both npm releases, and the patch the dsh-tui package ships."""
        self.current_node()
        self.pnpm()
        self._script("bin/pnpm", FAKE_PNPM)
        launcher = self.root / "home/.local/bin/dsh"
        launcher.parent.mkdir(parents=True, exist_ok=True)
        if not launcher.is_symlink():
            launcher.symlink_to(self.root / "home/.local/share/dsh/bin/dsh")
        self.view(self.DSH_VIEW, dsh)
        self.view(self.TUI_VIEW, tui)
        if patch is None:
            (self.fixtures / "cordis.patch.yml").unlink(missing_ok=True)
        else:
            (self.fixtures / "cordis.patch.yml").write_bytes(patch)

    def dsh_installed(self, *, patch: bytes | None = PATCH, mode: int = 0o644, patch_link: bool = False) -> Path:
        """A completed dsh install with its records, as an earlier sync left it."""
        home = self.root / "home"
        root = home / ".local/share/dsh"
        (root / "bin").mkdir(parents=True)
        for name in ("dsh", "dsh-tui"):
            (root / "bin" / name).write_text("#!/bin/sh\n")
            (root / "bin" / name).chmod(0o755)
        directory = root / "lib/node_modules/@deepseek-harness-tui/dsh-tui"
        directory.mkdir(parents=True)
        if patch_link:
            (self.root / "elsewhere.yml").write_bytes(patch or b"")
            (directory / "cordis.patch.yml").symlink_to(self.root / "elsewhere.yml")
        elif patch is not None:
            (directory / "cordis.patch.yml").write_bytes(patch)
            (directory / "cordis.patch.yml").chmod(mode)
        (home / ".local/state/dl").mkdir(parents=True, exist_ok=True)
        (home / ".local/state/dl/dsh").write_text("1.0.0\n")
        (home / ".local/state/dl/dsh-tui").write_text("2.0.0\n")
        return root

    def legacy_dsh(self, *, link: str | None = "../lib/node_modules/@deepseek-ai/dsh/lib/bin.js", file: bool = False, linked: bool = False) -> None:
        home = self.root / "home"
        package = home / ".local/lib/node_modules/@deepseek-ai/dsh"
        if linked:
            (self.root / "linked-dsh/lib").mkdir(parents=True, exist_ok=True)
            package.parent.mkdir(parents=True)
            package.symlink_to(self.root / "linked-dsh")
        else:
            (package / "lib").mkdir(parents=True)
        (package / "lib/bin.js").write_text("legacy\n")
        (home / ".local/bin").mkdir(parents=True, exist_ok=True)
        if file:
            (home / ".local/bin/dsh").unlink(missing_ok=True)
            (home / ".local/bin/dsh").write_text("#!/bin/sh\n")
            (home / ".local/bin/dsh").chmod(0o755)
        else:
            (home / ".local/bin/dsh").unlink(missing_ok=True)
            if link is not None:
                (home / ".local/bin/dsh").symlink_to(link.replace("<package>", str(package)))

    def with_legacy(self, **options):
        def prepare():
            self.dsh_ready()
            self.dsh_installed()
            self.legacy_dsh(**options)
        return prepare

    def test_dsh_install_repeat_and_upgrade_match_python(self):
        installed, current, upgraded = self.journey([
            (("dsh",), 0), (("dsh",), 0), lambda: self.view(self.TUI_VIEW, "2.1.0"), (("dsh",), 0)], self.dsh_ready)
        dsh_lines = [line for line in installed["stdout"] if "dsh" in line]
        self.assertEqual(dsh_lines, ["↓ Installing dsh (1.0.0) and dsh-tui (2.0.0) ...", "✓ Removed dsh-tui's stale tool-ralph patch row",
                          "✓ Installed dsh and dsh-tui under <root>/home/.local/share/dsh"])
        self.assertEqual(current["stdout"][-1], "· dsh and dsh-tui are current (1.0.0, 2.0.0)")
        self.assertEqual([line for line in upgraded["stdout"] if "dsh" in line][0], "↓ Installing dsh (1.0.0) and dsh-tui (2.1.0) ...")
        packages = "@deepseek-ai/dsh@1.0.0 @deepseek-harness-tui/dsh-tui@2.0.0"
        self.assertEqual([line for line in installed["log"] if line.startswith("npm install")],
                         [f"npm install --global --prefix <root>/home/.local/share/dsh {packages} | {NODE_PATH}"])
        self.assertEqual(installed["tree"][".local/state/dl/dsh"][0], "file")
        self.assertEqual(installed["tree"][".local/state/dl/dsh-tui"][0], "file")
        patch = ".local/share/dsh/lib/node_modules/@deepseek-harness-tui/dsh-tui/cordis.patch.yml"
        self.assertEqual(installed["tree"][patch][2], hashlib.sha256(PATCH.replace(STALE_ROW, b"")).hexdigest())
        self.assertIn("D\t<root>/home/.local/share/dsh", installed["ownership"][0])
        self.assertIn("F\t<root>/home/.local/state/dl/dsh-tui", installed["ownership"][0])
        self.assertEqual([line for line in current["log"] if line.startswith("npm install")], [])
        self.assertEqual(self.journey([(("dsh",), 0)], lambda: self.dsh_ready(patch=PATCH.replace(STALE_ROW, b"")))[0]["stdout"][-1],
                         "✓ Installed dsh and dsh-tui under <root>/home/.local/share/dsh")

    def test_dsh_repairs_the_patch_and_retires_the_legacy_package_like_python(self):
        def stale():
            patch = self.root / "home/.local/share/dsh/lib/node_modules/@deepseek-harness-tui/dsh-tui/cordis.patch.yml"
            patch.write_bytes(PATCH)
            patch.chmod(0o640)

        repaired = self.journey([(("dsh",), 0)], lambda: (self.dsh_ready(), self.dsh_installed(), stale()))[0]
        self.assertEqual(repaired["stdout"][-2:], ["✓ Removed dsh-tui's stale tool-ralph patch row", "· dsh and dsh-tui are current (1.0.0, 2.0.0)"])
        patch = ".local/share/dsh/lib/node_modules/@deepseek-harness-tui/dsh-tui/cordis.patch.yml"
        self.assertEqual(repaired["tree"][patch][:2], ("file", 0o640))
        self.assertEqual([path for path in repaired["tree"] if ".cordis.patch.yml." in path], [])
        for link in ("../lib/node_modules/@deepseek-ai/dsh/lib/bin.js", "<package>/lib/bin.js", None):
            with self.subTest(link=link):
                outcome = self.journey([(("dsh",), 1)], self.with_legacy(link=link))[0]
                self.assertNotIn(".local/lib/node_modules/@deepseek-ai/dsh", outcome["tree"])
                self.assertIn("npm uninstall --global --prefix <root>/home/.local @deepseek-ai/dsh", "\n".join(outcome["log"]))
        for options in ({"link": "/elsewhere"}, {"file": True}):
            with self.subTest(options=options):
                kept = self.journey([(("dsh",), 0 if options.get("file") else 1)], self.with_legacy(**options))[0]
                self.assertIn(".local/lib/node_modules/@deepseek-ai/dsh/lib/bin.js", kept["tree"])
                self.assertIn("· Keeping existing dsh launcher at <root>/home/.local/bin/dsh; leaving the previous npm package installed", kept["stdout"])
                self.assertEqual([line for line in kept["log"] if line.startswith("npm uninstall")], [])

    def test_dsh_refusals_match_python(self):
        root = self.root / "home/.local/share/dsh"

        def ready(**options):
            return lambda: self.dsh_ready(**options)

        def flagged(name: str, **options):
            def prepare():
                self.dsh_ready(**options)
                self.flag(name)
            return prepare

        def installed(**options):
            def prepare():
                self.dsh_ready()
                self.dsh_installed(**options)
            return prepare

        def stray_root():
            self.dsh_ready()
            root.mkdir(parents=True)

        def symlinked_root():
            self.dsh_ready()
            root.parent.mkdir(parents=True, exist_ok=True)
            root.symlink_to(self.root)
            (self.root / "home/.local/state/dl").mkdir(parents=True)
            (self.root / "home/.local/state/dl/dsh").write_text("1.0.0\n")

        def half_recorded_root():
            installed()()
            (self.root / "home/.local/state/dl/dsh-tui").unlink()
            (self.root / "home/.local/state/dl/dsh").write_text("0.9.0\n")

        def pnpm_missing():
            self.dsh_ready()
            (self.root / "bin/pnpm").unlink()

        def uninstall_fails():
            installed()()
            self.legacy_dsh()
            self.flag("fail-uninstall")

        def missing_dsh_record():
            installed()()
            (self.root / "home/.local/state/dl/dsh").unlink()

        def duplicated_row():
            installed(patch=PATCH + STALE_ROW)()

        def unwritable_directory():
            installed(patch=PATCH)()
            (root / "lib/node_modules/@deepseek-harness-tui/dsh-tui").chmod(0o500)

        def patch_directory():
            installed(patch=None)()
            (root / "lib/node_modules/@deepseek-harness-tui/dsh-tui/cordis.patch.yml").mkdir()

        patch_missing = "dsh-tui patch is missing or is a symlink"
        cannot = "cannot repair the dsh-tui compatibility patch"
        cases = [
            (ready(dsh=None), "no npm release found"), (ready(dsh="not-a-version"), "no npm release found"), (ready(dsh="1.0"), "no npm release found"),
            (ready(dsh="v1.0.0"), "no npm release found"), (ready(tui=None), "no dsh-tui release found"),
            (ready(tui="x.y.z"), "no dsh-tui release found"), (pnpm_missing, "pnpm is required by dsh-tui"),
            (flagged("fail-install"), "npm install failed"), (flagged("no-bin"), "npm packages did not install the dsh and dsh-tui commands"),
            (flagged("no-bin-dsh"), "npm packages did not install the dsh and dsh-tui commands"),
            (flagged("no-bin-dsh-tui"), "npm packages did not install the dsh and dsh-tui commands"), (missing_dsh_record, "already exists without dl install records"),
            (ready(patch=None), patch_missing), (stray_root, "already exists without dl install records"),
            (symlinked_root, "already exists without dl install records"), (half_recorded_root, "already exists without dl install records"),
            (installed(patch=None), patch_missing), (installed(patch_link=True), patch_missing), (patch_directory, patch_missing),
            (duplicated_row, cannot), (uninstall_fails, "could not remove the previous global dsh installation"),
        ]
        if os.geteuid() != 0:
            outcome = self.journey([(("dsh",), 1), lambda: (root / "lib/node_modules/@deepseek-harness-tui/dsh-tui").chmod(0o755)], unwritable_directory)[0]
            self.assertIn(cannot, json.dumps(outcome["report"]) + "\n".join(outcome["stderr"]))
        for prepare, detail in cases:
            with self.subTest(detail=detail, case=getattr(prepare, "__name__", "ready")):
                for flag in ("fail-install", "no-bin", "no-bin-dsh", "no-bin-dsh-tui", "fail-uninstall"):
                    self.unflag(flag)
                outcome = self.refusal(("dsh",), prepare, detail)
                self.assertEqual(outcome["report"][-1]["state"], "failed")

        def keeping(version: str | None):
            def prepare():
                self.dsh_ready(dsh=version)
                (root / "bin").mkdir(parents=True)
                (root / "bin/dsh").write_text("#!/bin/sh\n")
                (self.root / "home/.local/state/dl").mkdir(parents=True)
                (self.root / "home/.local/state/dl/dsh").write_text("1.0.0\n")
            return prepare

        for version in (None, "bad"):
            with self.subTest(kept=version):
                outcome = self.refusal(("dsh",), keeping(version), "Warning: keeping installed dsh (no npm release found; will retry next run)")
                self.assertEqual(outcome["tree"][".local/bin/dsh"][0], "link")


@unittest.skipUnless(test_integration.XSH, xsh_prepared.unavailable())
class XshFetchAuthorizationTests(unittest.TestCase):
    """The GitHub token reaches api.github.com and no other host, exactly where Python's `fetch` sends it."""

    URLS = (
        "https://api.github.com/repos/pnpm/pnpm/releases/latest", "https://API.GITHUB.COM/x", "https://user@api.github.com/x",
        "http://api.github.com:8080/x", "https://api.github.com:443", "https://api.github.com?x=1", "https://api.github.com/",
        "https://github.com/pnpm/pnpm/releases/download/v1/asset", "https://api.github.com.evil.example/x",
        "https://evil.example/api.github.com", "https://evil.example/?next=//api.github.com/x", "https://api.github.com@evil.example/x",
        "https://objects.githubusercontent.com/x", "https://sub.api.github.com/x", "https://api.github.com./x", "api.github.com/x",
        "https://[::1]/api.github.com",
    )

    def fetch(self, urls: tuple[str, ...], **env: str) -> list[str]:
        from urllib.parse import urlsplit

        directory = Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, directory, ignore_errors=True)
        fixtures = {}
        for url in urls:
            token = env.get("GITHUB_TOKEN") or env.get("GH_TOKEN")
            sent = f"Bearer {token}" if token and urlsplit(url).hostname == "api.github.com" else ""
            fixtures[url] = {"authorization": sent}
        (directory / "urls.json").write_text(json.dumps(fixtures))
        environment = xsh_prepared.environment(directory, env, SYNC_XSH_OFFLINE_URLS=str(directory / "urls.json"),
                                               XSH_MODULE_PATH=f"{test_integration.XSH_BUILDLIB}:{test_integration.SOURCE}")
        result = subprocess.run([test_integration.XSH, str(test_integration.SOURCE / "test_fetch_driver.xsh"), "--", *urls], env=environment,
                                text=True, capture_output=True, timeout=60, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.splitlines()

    def requiring(self, url: str, authorization: str, **env: str) -> str:
        """Fetch `url` from a fixture that answers only a request carrying exactly this Authorization header."""
        directory = Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, directory, ignore_errors=True)
        (directory / "urls.json").write_text(json.dumps({url: {"authorization": authorization}}))
        environment = xsh_prepared.environment(directory, env, SYNC_XSH_OFFLINE_URLS=str(directory / "urls.json"),
                                               XSH_MODULE_PATH=f"{test_integration.XSH_BUILDLIB}:{test_integration.SOURCE}")
        result = subprocess.run([test_integration.XSH, str(test_integration.SOURCE / "test_fetch_driver.xsh"), "--", url], env=environment,
                                text=True, capture_output=True, timeout=60, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def test_the_token_is_sent_only_where_python_sends_it(self):
        for env in ({"GITHUB_TOKEN": "tok-a"}, {"GH_TOKEN": "tok-b"}, {"GITHUB_TOKEN": "tok-a", "GH_TOKEN": "tok-b"}, {}):
            with self.subTest(env=sorted(env)):
                self.assertEqual(self.fetch(self.URLS, **env), ["ok 200"] * len(self.URLS))

    def test_the_header_is_present_on_api_github_com_and_absent_elsewhere(self):
        api = "https://api.github.com/repos/pnpm/pnpm/releases/latest"
        elsewhere = "https://github.com/pnpm/pnpm/releases/download/v1/asset"
        self.assertEqual(self.requiring(api, "Bearer tok-a", GITHUB_TOKEN="tok-a"), "ok 200")
        self.assertEqual(self.requiring(api, "Bearer tok-b", GH_TOKEN="tok-b"), "ok 200")
        self.assertEqual(self.requiring(api, "Bearer tok-a", GITHUB_TOKEN="tok-a", GH_TOKEN="tok-b"), "ok 200")
        self.assertEqual(self.requiring(api, "Bearer tok-b", GITHUB_TOKEN="tok-a", GH_TOKEN="tok-b"), "err HTTP status 401")
        self.assertEqual(self.requiring(api, "Bearer tok-a"), "err HTTP status 401")
        self.assertEqual(self.requiring(api, "", GITHUB_TOKEN="tok-a"), "err HTTP status 401")
        self.assertEqual(self.requiring(api, "", GITHUB_TOKEN=""), "ok 200")
        self.assertEqual(self.requiring(elsewhere, "", GITHUB_TOKEN="tok-a"), "ok 200")
        self.assertEqual(self.requiring(elsewhere, "Bearer tok-a", GITHUB_TOKEN="tok-a"), "err HTTP status 401")
        self.assertEqual(self.requiring("https://api.github.com.evil.example/x", "", GITHUB_TOKEN="tok-a"), "ok 200")
        self.assertEqual(self.requiring("https://api.github.com@evil.example/x", "", GITHUB_TOKEN="tok-a"), "ok 200")


if __name__ == "__main__":
    unittest.main()
