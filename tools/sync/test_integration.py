"""Exercise the public shell facade with disposable homes and fake leaf installers."""

from __future__ import annotations

import hashlib
import os
import sys
from pathlib import Path
import json
import shutil
import stat
import subprocess
import tempfile
import unittest
from unittest import mock

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
SYNC = SOURCE.parents[1] / "sync"
import xsh_prepared  # noqa: E402
XSH, XSH_BUILDLIB = xsh_prepared.runtime()



class HermeticEnvironmentTests(unittest.TestCase):
    """xsh_prepared builds every test environment from nothing and refuses one that reaches outside its test root."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()

    def test_an_environment_inherits_nothing_and_points_inside_its_root(self):
        inherited = {"SYNC_EXECUTOR": "xsh", "SYNC_TOLERATE": "links", "SYNC_XSH_CACHE": str(Path.home() / ".cache/usr-xsh"),
                     "XSH_PREPARED_CACHE": str(Path.home() / "Library/Caches/xsh/prepared"), "GITHUB_TOKEN": "secret",
                     "PYTHONPATH": "/inherited", "XDG_CONFIG_HOME": str(Path.home() / ".config")}
        with mock.patch.dict(os.environ, inherited):
            env = xsh_prepared.environment(self.root, path=[self.root / "bin"], DL_PROFILE="server")
        home = self.root / "home"
        self.assertEqual(env, {
            "LC_ALL": "C.UTF-8", "HOME": str(home), "XDG_CONFIG_HOME": f"{home}/.config", "XDG_CACHE_HOME": f"{home}/.cache",
            "XDG_DATA_HOME": f"{home}/.local/share", "XDG_STATE_HOME": f"{home}/.local/state", "TMPDIR": str(self.root / "tmp"),
            "XSH_PREPARED_CACHE": xsh_prepared.prepared_cache(), "SYNC_HOST_ROOT": str(self.root / "host-root"),
            "SYNC_APPLICATIONS_DIR": f"{home}/Applications", "GHOSTTY_APPLICATIONS_DIR": f"{home}/Applications",
            "SYNC_XSH_OFFLINE_URLS": str(self.root / "offline-urls.json"), "DL_PROFILE": "server",
            "PATH": os.pathsep.join([str(self.root / "bin"), "/usr/bin", "/bin", "/usr/sbin", "/sbin"])})
        self.assertEqual(json.loads(Path(env["SYNC_XSH_OFFLINE_URLS"]).read_text()), {})
        self.assertNotEqual(xsh_prepared.prepared_cache(), inherited["XSH_PREPARED_CACHE"])

    def test_a_leaked_variable_is_refused(self):
        env = xsh_prepared.environment(self.root)
        real = str(Path.home())
        leaks = {"HOME": real, "TMPDIR": "/tmp", "XDG_STATE_HOME": f"{real}/.local/state", "SYNC_HOST_ROOT": "/",
                 "SYNC_XSH_CACHE": f"{real}/.cache/usr-xsh", "SYNC_APPLICATIONS_DIR": "/Applications",
                 "XSH_PREPARED_CACHE": f"{real}/Library/Caches/xsh/prepared", "BUILDLIB_CACHE": f"{real}/.cache/laputa-buildlib",
                 "PATH": os.pathsep.join(["/opt/homebrew/bin", env["PATH"]]), "PYTHONPATH": f"{real}/site-packages",
                 "XSH_MODULE_PATH": f"{real}/buildlib/src/buildlib/xsh", "SYNC_FD_XSH": f"{real}/.local/bin/xsh"}
        for name, value in leaks.items():
            with self.subTest(name=name):
                with self.assertRaisesRegex(xsh_prepared.LeakedEnvironment, f"{name}={value.split(os.pathsep)[0]}"):
                    xsh_prepared.verify(dict(env, **{name: value}), self.root)
        for name in ("HOME", "SYNC_HOST_ROOT", "GHOSTTY_APPLICATIONS_DIR"):
            with self.subTest(unset=name), self.assertRaisesRegex(xsh_prepared.LeakedEnvironment, f"{name} is unset"):
                xsh_prepared.verify({key: value for key, value in env.items() if key != name}, self.root)
        parent = {"PATH": "/opt/homebrew/bin:/usr/bin:/bin", "SHELL": "/bin/zsh", "SYNC_JOBS": "2"}
        copied = dict(parent, **{name: env[name] for name in xsh_prepared.REDIRECTS})
        with self.assertRaisesRegex(xsh_prepared.LeakedEnvironment, "PATH=/opt/homebrew/bin, SHELL=/bin/zsh$"):
            xsh_prepared.verify(copied, self.root)
        with self.assertRaises(xsh_prepared.LeakedEnvironment):
            xsh_prepared.environment(self.root, HOME=real)

    @unittest.skipUnless(XSH, xsh_prepared.unavailable())
    def test_the_runtime_and_oracle_inputs_are_accepted(self):
        xsh_prepared.environment(self.root, SYNC_FD_XSH=XSH, SYNC_FD_XSH_ENTRY=str(Path(XSH_BUILDLIB) / "install.xsh"),
                                 XSH_MODULE_PATH=os.pathsep.join([XSH_BUILDLIB, str(SOURCE)]),
                                 PYTHONPATH=xsh_prepared.python_path(SOURCE / "offline", self.root / "shim"))


class FixtureTreeTests(unittest.TestCase):
    """xsh_prepared.tree lists a home without the test root, an inherited set-group-ID bit or a raw fingerprint."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()

    def home(self, setgid: bool) -> Path:
        home = self.root / ("setgid" if setgid else "plain")
        (home / "bin").mkdir(parents=True)
        (home / "cache/payload").mkdir(parents=True)
        tool = home / "bin/tool"
        tool.write_text(f"#!/bin/sh\nexec {self.root}/elsewhere\n")
        tool.chmod(0o755)
        (home / "link").symlink_to(tool)
        (home / "blob").write_bytes(b"\xff\x00")
        (home / "big").write_text("x" * (xsh_prepared.TEXT_LIMIT + 1))
        manifest = home / "dl-owned.verified.json"
        manifest.write_text(json.dumps({"schema": 1, "entries": {
            str(tool): {"kind": "F", "fingerprint": xsh_prepared.fingerprint(tool, "F")}, str(home / "link"): {"kind": "F", "fingerprint": "0" * 64}}}))
        for path in (home / "blob", home / "big", manifest):
            path.chmod(0o644)
        for path in (home / "bin", home):
            path.chmod(0o2755 if setgid else 0o755)
        if setgid and not home.stat().st_mode & stat.S_ISGID:
            self.skipTest("this user cannot set the set-group-ID bit on a directory here")
        return home

    def test_a_home_lists_without_the_test_root_or_host_bits(self):
        for setgid in (False, True):
            with self.subTest(setgid=setgid):
                home = self.home(setgid)
                name = home.name
                self.assertEqual(xsh_prepared.tree(home, self.root, ("cache",)), {
                    "big": "file 644 sha256:" + hashlib.sha256(b"x" * (xsh_prepared.TEXT_LIMIT + 1)).hexdigest(),
                    "bin": "dir 755",
                    "bin/tool": "file 755 text:#!/bin/sh\nexec $ROOT/elsewhere\n",
                    "blob": "file 644 sha256:" + hashlib.sha256(b"\xff\x00").hexdigest(),
                    "dl-owned.verified.json": 'file 644 text:{"entries": {"$ROOT/%s/bin/tool": {"fingerprint": "current", "kind": "F"}, '
                                              '"$ROOT/%s/link": {"fingerprint": "stale", "kind": "F"}}, "schema": 1}' % (name, name),
                    "link": f"link $ROOT/{name}/bin/tool",
                })

    def test_a_set_group_id_bit_the_home_lacks_is_listed(self):
        home = self.home(False)
        (home / "bin").chmod(0o2755)
        if not (home / "bin").stat().st_mode & stat.S_ISGID:
            self.skipTest("this user cannot set the set-group-ID bit on a directory here")
        self.assertEqual(xsh_prepared.tree(home, self.root)["bin"], "dir 2755")

    def test_fixture_update_preserves_inputs_and_replays_staged_observations(self):
        case = type(self)(self._testMethodName)
        overlay = self.root / "stage"
        module = Path(__file__).stem
        name = f"{type(self).__name__}.{self._testMethodName}.json"
        references = self.root / "fixtures"
        reference = references / module
        reference.mkdir(parents=True)
        (reference / name).write_text('["seed", "previous result"]\n')

        with mock.patch.dict(os.environ, {"SYNC_UPDATE_FIXTURES": str(overlay)}):
            fixture = xsh_prepared.Fixture(case, self.root, reference)
            self.assertEqual(xsh_prepared.given(fixture), "seed")
            fixture.check(f"{self.root}/current")
            self.assertTrue(case.doCleanups())

        staged = overlay / module / name
        self.assertEqual(json.loads(staged.read_text()), ["seed", "$ROOT/current"])
        self.assertEqual(json.loads((reference / name).read_text()), ["seed", "previous result"])
        with mock.patch.object(xsh_prepared, "FIXTURES", references), mock.patch.dict(
            os.environ, {"SYNC_FIXTURE_OVERLAY": str(overlay), xsh_prepared.UPDATE: ""}
        ):
            replay = xsh_prepared.Fixture(case, self.root)
            self.assertEqual(xsh_prepared.given(replay), "seed")
            replay.check(f"{self.root}/current")
            self.assertTrue(case.doCleanups())

    def test_platform_replay_requires_both_recordings(self):
        name = f"{type(self).__name__}.{self._testMethodName}"
        for platform in ("darwin", "linux"):
            (self.root / f"{name}.{platform}.json").write_text(json.dumps([platform]))
        with mock.patch.dict(os.environ, {xsh_prepared.UPDATE: ""}):
            fixture = xsh_prepared.Fixture(self, self.root, self.root)
            fixture.check(sys.platform)
            for platform in ("darwin", "linux"):
                branch = self.root / f"{name}.{platform}.json"
                branch.unlink()
                with self.assertRaisesRegex(AssertionError, f"fixtures/update test_integration {name} on {platform}"):
                    xsh_prepared.Fixture(self, self.root, self.root)
                branch.write_text(json.dumps([platform]))

    def test_paired_recordings_report_the_same_task_states(self):
        def states(value):
            match value:
                case {"name": str(), "state": str() as state, "detail": str()}:
                    yield state
                case dict():
                    for item in value.values():
                        yield from states(item)
                case list():
                    for item in value:
                        yield from states(item)

        pairs = sorted(xsh_prepared.FIXTURES.glob("*/*.linux.json"))
        self.assertTrue(pairs)
        differing = {}
        for linux in pairs:
            darwin = linux.with_name(linux.name.replace(".linux.json", ".darwin.json"))
            if darwin.is_file():
                recorded = [list(states(json.loads(path.read_text()))) for path in (linux, darwin)]
                if recorded[0] != recorded[1]:
                    differing[str(linux.relative_to(xsh_prepared.FIXTURES))] = recorded
        self.assertEqual(differing, {}, "a platform recording was updated without its pair; run sh tools/sync/fixtures/update on the other host")

    def test_fixture_update_refuses_an_absolute_path_outside_the_test_root(self):
        case = type(self)(self._testMethodName)
        with mock.patch.dict(os.environ, {"SYNC_UPDATE_FIXTURES": str(self.root / "stage")}):
            fixture = xsh_prepared.Fixture(case, self.root, self.root)
            fixture.check(str(Path(tempfile.gettempdir()).resolve() / "outside"))
            self.assertFalse(case.doCleanups())
        self.assertFalse((self.root / "stage").exists())


class SyncFixture(unittest.TestCase):
    """A disposable checkout and home with fake leaf installers."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        for relative in ("tools/sync", "dotfiles/base", "dotfiles/linux", "bin", "home", "host-root"):
            (self.root / relative).mkdir(parents=True, exist_ok=True)
        self.host_root = self.root / "host-root"
        shutil.copy2(SOURCE.parents[1] / "harnesses.json", self.root / "harnesses.json")
        switches = json.loads((self.root / "harnesses.json").read_text())
        (self.root / "harnesses.json").write_text(json.dumps(dict.fromkeys(switches, True)))
        shutil.copy2(SYNC, self.root / "sync")
        (self.root / "bootstrap").mkdir()
        self._script("bootstrap/buildlib-run", '#!/bin/sh\necho python-attempted >&2\nexit 99\n')
        self._script("bin/uname", '#!/bin/sh\nprintf "Linux\\n"\n')
        self.env = xsh_prepared.environment(self.root, path=[self.root / "bin"],
                                            DL_PROFILE="server", TARGET=str(self.root / "home"), SYNC_HOST_ROOT=str(self.host_root))

    def _script(self, path: str, content: str) -> None:
        file = self.root / path
        file.write_text(content)
        file.chmod(0o755)


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshToolsFixture(SyncFixture):
    """A disposable checkout with the real sync sources, a seeded tool cache, and the public launcher, offline."""

    BUNDLES = {
        "fd": ["fd"],
        "gluon": ["gluon-build", "meson", "ninja"],
        "git": ["bin/git", "bin/git-shell", "bin/git-upload-archive", "bin/git-upload-pack", "bin/git-receive-pack"],
        "cpython": ["bin/python3.15"],
    }
    REPOSITORIES = {"fd": "laputa-systems/fd", "gluon": "laputa-systems/gluon", "git": "laputa-systems/git-build",
                    "cpython": "laputa-systems/python-build"}
    VERSIONS = {"fd": "", "gluon": "", "git": "2.50.0", "cpython": "3.15.1"}

    def setUp(self):
        super().setUp()
        for source in [*(SOURCE / name for name in ("capabilities.py", "claude-worker.py", "pi-worker.py")),
                       *SOURCE.glob("*.xsh"), SOURCE / "usr-hook.pin.json"]:
            shutil.copy2(source, self.root / "tools/sync" / source.name)
        (self.root / "bin/uname").unlink()
        machine = {"arm64": "aarch64"}.get(os.uname().machine, os.uname().machine)
        self.triple = f"{machine}-apple-darwin" if sys.platform == "darwin" else f"{machine}-unknown-linux-musl"
        self.lock = self.root / "tools.lock.json"
        entries = {}
        for tool in self.BUNDLES:
            version = self.VERSIONS[tool]
            name = f"{tool}-{version}-{self.triple}.tar.xz" if version else f"{tool}-{self.triple}.tar.xz"
            digest = hashlib.sha256(tool.encode()).hexdigest()
            entries[tool] = {"repository": self.REPOSITORIES[tool], "tag": "release-test", "product": tool,
                             "version": version, "assets": {self.triple: {"name": name, "size": 1, "sha256": digest}}}
        self.lock.write_text(json.dumps({"schema": 1, "tools": entries}))
        self.env.update(USR_BUILDLIB_LOCK=str(self.lock), SYNC_JOBS="4")
        for name in ("launchctl", "codesign", "xattr"):
            self._script(f"bin/{name}", "#!/bin/sh\nexit 0\n")
        self.env.update(SYNC_APPLICATIONS_DIR=str(self.root / "home/Applications"), GHOSTTY_APPLICATIONS_DIR=str(self.root / "home/Applications"))
        self.xsh_env = dict(self.env, SYNC_FD_XSH=XSH, SYNC_FD_XSH_ENTRY=str(Path(XSH_BUILDLIB) / "install.xsh"))
        self.seed()

    def made(self, mode: int) -> int:
        """The mode of a new home directory given `mode`: Linux adds the set-group-ID bit under a set-group-ID TMPDIR, as on an adduser home."""
        return mode | ((self.root / "home").stat().st_mode & stat.S_ISGID)

    def setgid_home(self):
        """Give every home this test creates the set-group-ID bit, as Alpine's adduser home passes it down, or skip where it is not inherited (macOS)."""
        self.root.chmod(0o2755)
        self.reset_home()
        if not self.made(0):
            self.skipTest("this filesystem does not pass a set-group-ID bit to new directories (macOS)")

    def seed(self):
        cache = self.root / "home/.local/share/buildlib/cache"
        for tool, members in self.BUNDLES.items():
            payload = cache / tool / hashlib.sha256(tool.encode()).hexdigest()
            for member in members:
                program = payload / member
                program.parent.mkdir(parents=True, exist_ok=True)
                program.write_text("#!/bin/sh\nexit 0\n")
                program.chmod(0o755)
        (cache / "cpython" / hashlib.sha256(b"cpython").hexdigest() / "bin/python3").symlink_to("python3.15")

    def reset_home(self):
        shutil.rmtree(self.root / "home")
        (self.root / "home").mkdir()
        self.seed()

    def claimed_files(self) -> list[str]:
        """The ownership record's lines other than directory claims: what an install that changed nothing must leave empty."""
        record = self.root / "home/.local/state/sync/dl-owned"
        return [line for line in record.read_text().splitlines() if not line.startswith("E\t")] if record.exists() else []

    def sync_with(self, executor: str, *args: str, status: int = 0) -> subprocess.CompletedProcess[str]:
        env = self.xsh_env
        xsh_prepared.verify(env, self.root)
        result = subprocess.run(["sh", str(self.root / "sync"), *args], env=env, text=True, capture_output=True, timeout=120)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        self.assertNotIn("python-attempted", result.stderr)
        return result

    def report(self, executor: str, *args: str, status: int = 0):
        return json.loads(self.sync_with(executor, "tools", *args, "--json", status=status).stdout.splitlines()[-1])["tasks"]


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshToolsIntegrationTests(XshToolsFixture):
    """The tools fixture the release and bundle tests extend; the locked-layout cases themselves are `test_integration.xsh`."""


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshHomeFixture(XshToolsFixture):
    """The tools fixture plus the host files and comparisons the home graph commands need."""

    maxDiff = 4000

    def setUp(self):
        super().setUp()
        for relative in ("host/alpine/tools-server.txt", "host/macos/Brewfile"):
            (self.root / relative).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(SOURCE.parents[1] / relative, self.root / relative)
        self._script("bin/brew", "#!/bin/sh\nexit 1\n")

    def switch(self, **changes: bool) -> None:
        path = self.root / "harnesses.json"
        switches = json.loads(path.read_text())
        switches.update({name.replace("_", "-"): value for name, value in changes.items()})
        path.write_text(json.dumps(switches))



if __name__ == "__main__":
    unittest.main()
