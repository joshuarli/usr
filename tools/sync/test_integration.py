"""Exercise the public shell facade with disposable homes and fake leaf installers."""

from __future__ import annotations

import hashlib
import io
import os
import re
import sys
import time
from pathlib import Path
import json
import shutil
import stat
import subprocess
import tarfile
import tempfile
import unittest
from unittest import mock

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
SYNC = SOURCE.parents[1] / "sync"
import xsh_prepared  # noqa: E402
XSH, XSH_BUILDLIB = xsh_prepared.runtime()


SYNC_SHIM = """#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
cd "$root"
if [ -n "${SYNC_FD_XSH:-}${SYNC_XSH_LOCK:-}" ]; then
  exec sh "$root/sync-launcher" "$@"
fi
: "${HOME:?HOME is required}"
exec sh "$root/bootstrap/buildlib-run" -- -P -s "$root/tools/sync/main.py" "$@"
"""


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


class SyncFixture(unittest.TestCase):
    """A disposable checkout and home with fake leaf installers."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        for relative in ("tools/sync", "dotfiles/base", "dotfiles/linux", "bin", "home", "host-root"):
            (self.root / relative).mkdir(parents=True, exist_ok=True)
        self.host_root = self.root / "host-root"
        for name in ("main.py", "uninstall.py", "ownership.py", "links.py", "link_plan.py", "link_apply.py", "link_recovery.py", "pi_extensions.py", "report.py", "auth.py", "pi_auth.py", "harnesses.py", "host_files.py"):
            shutil.copy2(SOURCE / name, self.root / "tools/sync" / name)
        shutil.copy2(SOURCE.parents[1] / "harnesses.json", self.root / "harnesses.json")
        switches = json.loads((self.root / "harnesses.json").read_text())
        (self.root / "harnesses.json").write_text(json.dumps(dict.fromkeys(switches, True)))
        shutil.copy2(SYNC, self.root / "sync-launcher")
        self._script("sync", SYNC_SHIM)
        (self.root / "bootstrap").mkdir()
        self._script("bootstrap/buildlib-run", f'#!/bin/sh\n[ "$1" != -- ] || shift\nexec "{sys.executable}" "$@"\n')
        self._script("bin/uname", '#!/bin/sh\nprintf "Linux\\n"\n')
        self._script("dotfiles/migrate-pinact.sh", "#!/bin/sh\nexit 0\n")
        (self.root / "tools/sync/installer.py").write_text('''from pathlib import Path
import time

CTRS_GUEST_FILES = ("Image", "initramfs.cpio", "data.img")


class SkipInstall(Exception):
    def __init__(self, tool, reason):
        super().__init__(f"{tool}: {reason}")
        self.tool = tool
        self.reason = reason


def default_tools(os_name, arch, profile, server_tools=None, *, rustup=False, harness_switches=None):
    return ["nodejs", "cmd", "parallel-a", "parallel-b"]


def agent_desktop_bundle_problem(binary):
    raise AssertionError("unexpected desktop probe")


class Installer:
    def __init__(self, home, env=None):
        self.home = Path(home)
        self.env = env or {}
        self.claims = []
        self.removed = set()
        self.changed = False

    def _write(self, name):
        path = self.home / ".local/bin" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#!/bin/sh\\nexit 0\\n")
        path.chmod(0o755)
        return path

    def observe_locked(self, tool):
        return None

    def install(self, tool):
        home = self.home
        if tool == "lease-tool":
            (home / "installer-ready").touch()
            while not (home / "installer-release").exists():
                time.sleep(0.02)
            path = self._write("lease-tool")
            self.claims.append(("F", path))
            self.changed = True
            return
        if tool in ("parallel-a", "parallel-b"):
            (home / f"started-{tool}").touch()
            other = "parallel-b" if tool == "parallel-a" else "parallel-a"
            for _ in range(250):
                if (home / f"started-{other}").exists():
                    break
                time.sleep(0.02)
            else:
                raise SkipInstall(tool, "barrier timeout")
            path = self._write(tool)
            self.claims.append(("F", path))
            self.changed = True
            with (home / "installed").open("a") as stream:
                stream.write(tool + "\\n")
            return
        with (home / "installed").open("a") as stream:
            stream.write(tool + "\\n")
        for name in (["node", "npm"] if tool == "nodejs" else [tool]):
            self._write(name)
''')
        self.env = xsh_prepared.environment(self.root, path=[self.root / "bin"], PYTHONPATH=xsh_prepared.python_path(),
                                            DL_PROFILE="server", TARGET=str(self.root / "home"), SYNC_HOST_ROOT=str(self.host_root))

    def _script(self, path: str, content: str) -> None:
        file = self.root / path
        file.write_text(content)
        file.chmod(0o755)

    def run_sync(self, *args: str, success: bool = True):
        xsh_prepared.verify(self.env, self.root)
        result = subprocess.run(["sh", str(self.root / "sync"), *args], env=self.env,
                                text=True, capture_output=True, timeout=20)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result



class SyncIntegrationTests(SyncFixture):
    def test_named_command_installs_only_dependency_closure(self):
        self.run_sync("tools", "cmd")
        self.assertEqual((self.root / "home/installed").read_text().splitlines(), ["nodejs", "cmd"])
        self.run_sync("tools", "cmd")
        self.assertEqual((self.root / "home/installed").read_text().splitlines(),
                         ["nodejs", "cmd", "nodejs", "cmd"])

    def test_zig_plan_and_doctor_report_managed_optional_tool(self):
        home = self.root / "home"
        state = home / ".local/state/dl/zig"
        state.parent.mkdir(parents=True)
        state.write_text("{}\n")
        self._script("dotfiles/doctor", "#!/bin/sh\nexit 0\n")
        for command in ("plan", "doctor"):
            result = self.run_sync(command, "--json", "--show-all", success=(command == "plan"))
            report = json.loads(result.stdout.strip().splitlines()[-1])
            zig = next(item for item in report["tasks"] if item["name"] == "tool:zig")
            self.assertEqual(zig["state"], "apply")
            self.assertIn("zig", zig["detail"])

    def test_doctor_helpers_run_on_the_interpreter_running_sync(self):
        """The doctor's Python helpers run on sync's own interpreter, not whichever python3 PATH finds first, which a fresh Alpine lacks."""
        self._script("dotfiles/doctor", "#!/bin/sh\npython3 -c 'import sys; print(sys.executable)' > \"$HOME/doctor-python\"\n")
        self.run_sync("doctor", success=False)
        self.assertEqual(Path((self.root / "home/doctor-python").read_text().strip()).resolve().parent,
                         Path(sys.executable).resolve().parent)

    def test_cold_offline_plan_doctor_and_links(self):
        self._script("dotfiles/doctor", "#!/bin/sh\nexit 0\n")
        self._script("bin/curl", "#!/bin/sh\ntouch \"$HOME/network-attempt\"\nexit 1\n")
        source = self.root / "dotfiles/base/cold-start"
        source.write_text("ready")
        self.run_sync("plan")
        self.run_sync("doctor", success=False)
        self.run_sync("links")
        self.assertEqual((self.root / "home/cold-start").read_text(), "ready")
        self.assertFalse((self.root / "home/network-attempt").exists())
        self.assertFalse((self.root / "home/.local/share/buildlib").exists())

    def test_links_plan_and_apply_without_sym_shell(self):
        source = self.root / "dotfiles/base/.config/app.conf"
        source.parent.mkdir(parents=True, exist_ok=True)
        source.write_text("hello")
        plan = self.run_sync("plan").stdout
        self.assertIn("LINK:", plan)
        self.assertFalse((self.root / "home/.config/app.conf").exists())
        self.run_sync("links")
        link = self.root / "home/.config/app.conf"
        self.assertTrue(link.is_symlink())
        self.assertEqual(link.read_text(), "hello")
        self.run_sync("links")
        report = json.loads(self.run_sync("plan", "--json").stdout.strip().splitlines()[-1])
        self.assertEqual({task["name"]: task["state"] for task in report["tasks"]}["links"], "current")

    def test_links_foreign_file_blocks_entire_apply(self):
        self.root.joinpath("dotfiles/base/first").write_text("first")
        self.root.joinpath("dotfiles/base/second").write_text("second")
        self.root.joinpath("home/second").write_text("custom")
        self.run_sync("links", success=False)
        self.assertEqual(self.root.joinpath("home/second").read_text(), "custom")
        self.assertFalse(self.root.joinpath("home/first").exists())

    def test_link_and_tool_sync_share_one_interprocess_ownership_lease(self):
        from ownership import records, read_manifest
        source = self.root / "dotfiles/base/.profile"
        source.write_text("source")
        tool = subprocess.Popen(["sh", str(self.root / "sync"), "tools", "lease-tool"], env=self.env,
                                text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        ready = self.root / "home/installer-ready"
        released = self.root / "home/installer-release"
        link = None
        try:
            for _ in range(150):
                if ready.exists(): break
                self.assertIsNone(tool.poll(), "installer exited before readiness")
                time.sleep(0.02)
            self.assertTrue(ready.exists(), "installer did not reach locked state")
            link = subprocess.Popen(["sh", str(self.root / "sync"), "links"], env=self.env,
                                    text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            time.sleep(0.12)
            self.assertIsNone(link.poll(), "link sync must block on tool's ownership lease")
            self.assertFalse((self.root / "home/.profile").exists())
        finally:
            released.touch()
            tool_out, tool_err = tool.communicate(timeout=12)
            self.assertEqual(tool.returncode, 0, tool_out + tool_err)
            if link is not None:
                link_out, link_err = link.communicate(timeout=12)
                self.assertEqual(link.returncode, 0, link_out + link_err)
        ownership = self.root / "home/.local/state/sync/dl-owned"
        found = records(ownership)
        self.assertIn(("F", self.root / "home/.local/bin/lease-tool"), found)
        self.assertIn(("F", self.root / "home/.profile"), found)
        proofs = read_manifest(ownership)
        self.assertIn(str(self.root / "home/.profile"), proofs)
        self.assertIn(str(self.root / "home/.local/bin/lease-tool"), proofs)

    def test_symlinked_ownership_lease_is_refused(self):
        self.root.joinpath("dotfiles/base/.profile").write_text("source")
        state = self.root / "home/.local/state/sync"
        state.mkdir(parents=True)
        outside = self.root / "foreign-lock"
        outside.write_text("keep")
        (state / "dl-owned.lock").symlink_to(outside)
        result = self.run_sync("links", success=False)
        self.assertIn("failed", result.stdout.lower())
        self.assertEqual(outside.read_text(), "keep")
        self.assertFalse((self.root / "home/.profile").exists())

    def test_parallel_tools_meet_at_barrier(self):
        self.run_sync("tools", "parallel-a", "parallel-b")
        self.assertEqual(sorted((self.root / "home/installed").read_text().splitlines()),
                         ["parallel-a", "parallel-b"])
        from ownership import records
        found = records(self.root / "home/.local/state/sync/dl-owned")
        self.assertIn(("F", self.root / "home/.local/bin/parallel-a"), found)
        self.assertIn(("F", self.root / "home/.local/bin/parallel-b"), found)

    def test_merge_claims_dedupes_and_removes_superseded_records(self):
        from ownership import merge_claims, records
        ownership = self.root / "home/.local/state/sync/dl-owned"
        ownership.parent.mkdir(parents=True, exist_ok=True)
        ownership.write_text("F\t/home/old\nD\t/home/old-dir\nE\t/home/empty\n")
        merge_claims(ownership, {("F", Path("/home/old")), ("F", Path("/home/new")),
                                 ("E", Path("/home/empty"))}, {Path("/home/old-dir")})
        self.assertEqual(records(ownership), {("F", Path("/home/old")),
                                              ("F", Path("/home/new")),
                                              ("E", Path("/home/empty"))})
        merge_claims(ownership, {("F", Path("/home/new"))})
        self.assertEqual(len(ownership.read_text().splitlines()), 3)

    def test_plan_does_not_change_home(self):
        self.assertIn("nodejs", self.run_sync("list").stdout)
        plan = self.run_sync("plan").stdout
        self.assertRegex(plan, r"(?m)^  apply +tool:nodejs ")
        self.assertRegex(plan, r"(?m)^  apply +tool:cmd ")
        self.assertFalse((self.root / "home/installed").exists())

    def test_alpine_host_setup_reads_the_host_root_not_the_real_etc(self):
        def alpine():
            report = json.loads(self.run_sync("plan", "--json").stdout.strip().splitlines()[-1])
            return {task["name"]: (task["state"], task["detail"]) for task in report["tasks"]}.get("host:alpine")

        self.assertIsNone(alpine())
        (self.host_root / "etc/unbound").mkdir(parents=True)
        (self.host_root / "etc/os-release").write_text("ID=alpine\n")
        self.assertEqual(alpine(), ("apply", "Alpine Unbound not configured"))
        config = self.host_root / "etc/unbound/unbound.conf"
        config.write_text("server:\n")
        self._script("bin/unbound-checkconf", f'#!/bin/sh\n[ "$1" = "{config}" ]\n')
        self.assertEqual(alpine(), ("check", "Unbound config valid"))
        relative = subprocess.run(["sh", str(self.root / "sync"), "plan"], env=dict(self.env, SYNC_HOST_ROOT="host-root"),
                                  text=True, capture_output=True, timeout=20)
        self.assertNotEqual(relative.returncode, 0)
        self.assertIn("sync: SYNC_HOST_ROOT must be an absolute path", relative.stderr)

    def test_fleet_doctor_matches_real_probe_exit_codes(self):
        import io
        import fleet
        git_env = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                   "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}

        def git(*args, cwd=None):
            subprocess.run(["git", "-C", str(cwd or self.root), *args], check=True,
                           capture_output=True, text=True, env={**self.env, **git_env})

        def fleet_doctor():
            def runner(host, script, timeout):
                return subprocess.run(["sh", "-c", script], cwd=self.root, capture_output=True, text=True,
                                      check=False, timeout=60, env={**self.env, **git_env})
            out = io.StringIO()
            original = sys.stdout
            sys.stdout = out
            try:
                code = fleet.main(["doctor"], run=runner, policy={"hosts": {"work": "100.0.0.1"}}, mine={"100.0.0.1"})
            finally:
                sys.stdout = original
            return code, out.getvalue()

        bare = self.root / "origin.git"
        self._script("dotfiles/doctor", "#!/bin/sh\nexit 0\n")
        shared = self.root / "home/.config/sh"
        shared.mkdir(parents=True, exist_ok=True)
        (shared / "config.sh").write_text("# fixture stub\n")
        (self.root / ".gitignore").write_text("origin.git/\n")
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(bare)], check=True,
                       capture_output=True, env={**self.env, **git_env})
        git("init", "-q", "-b", "main")
        git("add", ".")
        git("commit", "-q", "-m", "fixture")
        git("remote", "add", "origin", str(bare))
        git("push", "-q", "-u", "origin", "main")

        code, text = fleet_doctor()
        self.assertEqual(code, 1)
        self.assertIn("✗", text)
        self.run_sync("apply")
        git("add", ".")
        git("commit", "-q", "-m", "applied")
        git("push", "-q", "origin", "main")
        code, text = fleet_doctor()
        self.assertEqual(code, 0, text)
        self.assertIn("✓", text)

        self._script("dotfiles/doctor", "#!/bin/sh\nprintf 'problem: simulated legacy failure\\n'\nexit 1\n")
        code, text = fleet_doctor()
        self.assertEqual(code, 1)
        self.assertIn("sync doctor: problem: simulated legacy failure", text)
        self.assertNotIn("✓", text)


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshLinksIntegrationTests(SyncFixture):
    """`sync links` and `sync layers` through the public launcher, checked against recorded observations."""

    def setUp(self):
        super().setUp()
        self.fixture = xsh_prepared.Fixture(self, self.root)
        for source in SOURCE.glob("*.xsh"):
            shutil.copy2(source, self.root / "tools/sync" / source.name)
        self._script("bin/uname", '#!/bin/sh\ncase "$1" in -m) echo x86_64 ;; *) echo Linux ;; esac\n')
        self._script("bootstrap/buildlib-run", f'#!/bin/sh\n[ -z "$SYNC_FD_XSH" ] || {{ echo python-attempted >&2; exit 99; }}\n'
                                               f'[ "$1" != -- ] || shift\nexec "{sys.executable}" "$@"\n')
        layers = {"base/.bashrc": "bash", "base/.config/mpv/mpv.conf": "mpv", "base/agent/.sym-dir": "",
                  "base/agent/keep": "keep", "base/.codex/AGENTS.md": "agents", "linux/.profile": "profile"}
        for relative, text in layers.items():
            path = self.root / "dotfiles" / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        (self.root / "dotfiles/base/.claude").mkdir()
        (self.root / "dotfiles/base/.claude/AGENTS.md").symlink_to("../.codex/AGENTS.md")
        subprocess.run(["git", "init", "-q", str(self.root)], env=self.env, check=True)
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles"], env=self.env, check=True)
        self.xsh_env = dict(self.env, SYNC_FD_XSH=XSH, SYNC_FD_XSH_ENTRY=str(Path(XSH_BUILDLIB) / "install.xsh"))

    def invoke(self, *args: str, status: int = 0) -> subprocess.CompletedProcess[str]:
        env = self.xsh_env if self.fixture.executor == "xsh" else self.env
        xsh_prepared.verify(env, self.root)
        result = subprocess.run(["sh", str(self.root / "sync"), *args], env=env, text=True, capture_output=True, timeout=120)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        self.assertNotIn("python-attempted", result.stderr)
        return result

    def home_state(self) -> dict[str, str]:
        return xsh_prepared.tree(self.root / "home", self.root, read_file=xsh_prepared.sorted_ownership)

    def test_links_report_and_state(self):
        lines = xsh_prepared.host_text(self.invoke("links", "--json").stdout).splitlines()
        self.fixture.check((lines[:-1], json.loads(lines[-1]), self.home_state()))
        lease = (self.root / "home/.local/state/sync/dl-owned.lock").stat()
        repeat = json.loads(self.invoke("links", "--json").stdout)
        self.assertEqual([(task["name"], task["state"]) for task in repeat["tasks"]], [("links", "current")])
        repeated = (self.root / "home/.local/state/sync/dl-owned.lock").stat()
        self.assertEqual((repeated.st_ino, repeated.st_mtime_ns), (lease.st_ino, lease.st_mtime_ns))
        self.fixture.check(xsh_prepared.host_text(self.invoke("links", "--show-all").stdout))

    @unittest.skipIf(xsh_prepared.recording(), "the lease mode assertion is specific to XSH")
    def test_a_world_readable_writer_lease_is_narrowed_in_place(self):
        lease = self.root / "home/.local/state/sync/dl-owned.lock"
        lease.parent.mkdir(parents=True)
        lease.write_text("")
        lease.chmod(0o644)
        before = lease.stat()
        self.invoke("links")
        after = lease.stat()
        self.assertEqual((stat.S_IMODE(after.st_mode), after.st_ino), (0o600, before.st_ino))

    def test_links_converge_before_and_after_source_removal(self):
        self.invoke("links")
        produced = self.home_state()
        repeat = json.loads(self.invoke("links", "--json").stdout)
        self.assertEqual(repeat["tasks"][0]["state"], "current")
        self.assertEqual(self.home_state(), produced)
        self.fixture.check(produced)
        (self.root / "dotfiles/base/.bashrc").unlink()
        self.invoke("links")
        repeat = json.loads(self.invoke("links", "--json").stdout)
        self.assertEqual(repeat["tasks"][0]["state"], "current")
        self.assertNotIn(".bashrc", self.home_state())
        self.fixture.check(self.home_state())

    def test_conflict_and_tolerance(self):
        (self.root / "home/.bashrc").write_text("custom")
        for env in ({}, {"SYNC_TOLERATE": "links"}):
            self.env.update(env)
            self.xsh_env.update(env)
            status = 0 if env else 1
            self.fixture.check(xsh_prepared.host_text(self.invoke("links", status=status).stdout))
        self.assertEqual((self.root / "home/.bashrc").read_text(), "custom")

    def test_links_create_parent_directories_with_private_write_access(self):
        self.invoke("links")
        directories = {path: mode for path, mode in self.home_state().items() if mode.startswith("dir ")}
        self.fixture.check(directories)
        self.assertTrue(directories)
        self.assertFalse({name: mode for name, mode in directories.items() if int(mode.split()[1], 8) & 0o022})

    def test_layers_reject_duplicate_owners(self):
        self.invoke("layers")
        (self.root / "dotfiles/linux/.bashrc").write_text("duplicate")
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles"], env=self.env, check=True)
        detail = self.invoke("layers", status=1).stderr.splitlines()[-1]
        self.fixture.check(detail)
        self.assertEqual(detail, "sync: duplicate link owner: .bashrc")

    def test_links_refuse_all(self):
        refusal = self.invoke("links", "--all", status=1)
        self.fixture.check(refusal.stderr.splitlines()[-1])
        self.assertIn("links --all: --all selects all machines", refusal.stderr)

    @unittest.skipIf(xsh_prepared.recording(), "negative control requires a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        source = self.fixture.path.with_name("XshLinksIntegrationTests.test_links_refuse_all.json")
        recorded, = json.loads(source.read_text())
        directory = self.root / "corrupted"
        directory.mkdir()
        (directory / self.fixture.path.name).write_text(json.dumps([recorded + " changed"]))
        self.fixture = xsh_prepared.Fixture(self, self.root, directory)
        with self.assertRaisesRegex(self.failureException, "observation 1"):
            self.test_links_refuse_all()


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshToolsFixture(SyncFixture):
    """A disposable checkout with the real sync sources, a seeded tool cache, and both executors behind the public launcher, offline."""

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
        for source in [*SOURCE.glob("*.py"), *SOURCE.glob("*.xsh"), SOURCE / "usr-hook.pin.json"]:
            shutil.copy2(source, self.root / "tools/sync" / source.name)
        (self.root / "bin/uname").unlink()
        self._script("bootstrap/buildlib-run", f'#!/bin/sh\n[ -z "$SYNC_FD_XSH" ] || {{ echo python-attempted >&2; exit 99; }}\n'
                                               f'[ "$1" != -- ] || shift\nexec "{sys.executable}" "$@"\n')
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
        self.env.update(USR_BUILDLIB_LOCK=str(self.lock), SYNC_JOBS="4", PYTHONPATH=xsh_prepared.python_path(SOURCE / "offline"))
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

    def sync_with(self, executor: str, *args: str, status: int = 0) -> subprocess.CompletedProcess[str]:
        env = self.xsh_env if executor == "xsh" else self.env
        xsh_prepared.verify(env, self.root)
        result = subprocess.run(["sh", str(self.root / "sync"), *args], env=env, text=True, capture_output=True, timeout=120)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        self.assertNotIn("python-attempted", result.stderr)
        return result

    def report(self, executor: str, *args: str, status: int = 0):
        return json.loads(self.sync_with(executor, "tools", *args, "--json", status=status).stdout.splitlines()[-1])["tasks"]


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshToolsIntegrationTests(XshToolsFixture):
    """`sync tools` for locked layouts through the public launcher, checked against recorded observations."""

    def setUp(self):
        super().setUp()
        if type(self) is XshToolsIntegrationTests:
            self.fixture = xsh_prepared.Fixture(self, self.root)

    def home_tree(self) -> dict[str, str]:
        return xsh_prepared.tree(self.root / "home", self.root, (".local/share/buildlib/cache",),
                                 read_file=xsh_prepared.sorted_ownership)

    def test_locked_layouts(self):
        tools = ["python3", "git", "gluon", "fd"]
        tasks = self.report(self.fixture.executor, *tools)
        state = self.home_tree()
        self.fixture.check((tasks, state))
        self.assertEqual([task["state"] for task in tasks], ["applied"] * 4)
        self.assertEqual(self.report(self.fixture.executor, *tools), tasks)
        self.assertEqual(self.home_tree(), state)

    def test_a_killed_run_leaves_no_claims_lease_behind(self):
        """A claims lease left by a killed run is removed by the next writer, since no live run can own it."""
        state = self.root / "home/.local/state/sync"
        state.mkdir(parents=True)
        stale = state / "dl-owned.999999.claims"
        stale.write_text("")
        unrelated = state / "dl-owned.notes"
        unrelated.write_text("kept")
        self.report(self.fixture.executor, "fd")
        self.assertEqual(sorted(path.name for path in state.iterdir()), ["dl-owned", "dl-owned.lock", "dl-owned.notes", "dl-owned.verified.json"])

    def test_retired_git_layout_and_legacy_releases(self):
        def legacy():
            home = self.root / "home"
            (home / ".local/share/git/releases/old").mkdir(parents=True)
            (home / ".local/bin").mkdir(parents=True)
            (home / ".local/bin/git-sh-setup").symlink_to(home / ".local/share/git/current/git-sh-setup")
            exclude = home / ".local/share/git-core/templates/info/exclude"
            exclude.parent.mkdir(parents=True)
            exclude.write_text("# git ls-files --others --exclude-from=.git/info/exclude\n# Lines that start with '#' are comments.\n")
            owned = home / ".local/state/sync/dl-owned"
            owned.parent.mkdir(parents=True)
            owned.write_text(f"D\t{home}/.local/share/git/releases\nF\t{home}/.bashrc\n")
        legacy()
        self.fixture.check((self.report(self.fixture.executor, "git"), self.home_tree()))
        home = self.root / "home"
        self.assertFalse((home / ".local/share/git/releases").exists())
        self.assertFalse((home / ".local/bin/git-sh-setup").is_symlink())
        self.assertFalse((home / ".local/share/git-core").exists())
        owned = (home / ".local/state/sync/dl-owned").read_text().splitlines()
        self.assertIn(f"F\t{home}/.bashrc", owned)
        self.assertNotIn(f"D\t{home}/.local/share/git/releases", owned)

    def pin_usr_hook(self, seed: bytes = b"usr-hook"):
        digest = hashlib.sha256(seed).hexdigest()
        name = f"usr-hook-{self.triple}.tar.xz"
        pin = self.root / "usr-hook.pin.json"
        pin.write_text(json.dumps({"schema": 1, "repository": "joshuarli/usr", "tag": "usr-hook-release-" + "a" * 40,
                                   "assets": {self.triple: {"name": name, "size": 1, "sha256": digest}}}))
        payload = self.root / "home/.local/share/buildlib/cache/usr-hook" / digest
        payload.mkdir(parents=True, exist_ok=True)
        (payload / "usr-hook").write_text("#!/bin/sh\nprintf 'usr-hook 0.1.0\\n'\n")
        (payload / "usr-hook").chmod(0o755)
        (payload / "THIRD-PARTY-NOTICES.txt").write_text("notices\n")
        self.env["USR_HOOK_PIN"] = self.xsh_env["USR_HOOK_PIN"] = str(pin)
        return payload

    def test_usr_hook_install_and_retirement(self):
        executor = self.fixture.executor
        tampered = self.pin_usr_hook(b"one")
        installed = self.report(executor, "usr-hook")
        state = self.home_tree()
        (self.root / "home/.local/state/dl/usr-hook").unlink()
        repeat = self.report(executor, "usr-hook")
        restored = self.home_tree()
        claimed = self.pin_usr_hook(b"two")
        self.report(executor, "usr-hook")
        active = self.pin_usr_hook(b"three")
        self.report(executor, "usr-hook")
        stray = self.pin_usr_hook(b"stray")
        (tampered / "THIRD-PARTY-NOTICES.txt").write_text("changed\n")
        self.env["USR_HOOK_PIN"] = self.xsh_env["USR_HOOK_PIN"] = str(self.root / "absent.pin.json")
        retired = self.report(executor, "usr-hook")
        kept = [path.exists() for path in (tampered, claimed, active, stray)]
        after = self.home_tree()
        self.fixture.check((installed, state, repeat, restored, retired, after, kept))
        self.assertEqual([task["state"] for task in installed + repeat + retired], ["applied"] * 3)
        self.assertRegex(repeat[0]["detail"], r"^usr-hook [0-9a-f]{12} is current$")
        self.assertEqual(restored, state)
        self.assertTrue(state[".local/bin/usr-hook"].endswith("/usr-hook"))
        self.assertNotIn(".local/bin/usr-hook", after)
        self.assertNotIn(".local/state/dl/usr-hook", after)
        self.assertEqual(kept, [True, False, False, True])

    def test_usr_hook_retirement_keeps_an_unexpected_payload(self):
        payload = self.pin_usr_hook()
        (payload / "extra").write_text("unexpected\n")
        state = self.root / "home/.local/state/dl/usr-hook"
        state.parent.mkdir(parents=True)
        state.write_text(payload.name + "\n")
        self.env["USR_HOOK_PIN"] = self.xsh_env["USR_HOOK_PIN"] = str(self.root / "absent.pin.json")
        tasks = self.report(self.fixture.executor, "usr-hook")
        kept = sorted(path.name for path in payload.iterdir())
        self.fixture.check((tasks, state.exists(), kept))
        self.assertFalse(state.exists())
        self.assertEqual(kept, ["THIRD-PARTY-NOTICES.txt", "extra", "usr-hook"])

    def serve(self, urls: dict[str, Path | int]):
        """Answer the listed URLs from files or with an HTTP status; both executors refuse every other URL."""
        fixtures = self.root / "urls.json"
        fixtures.write_text(json.dumps({url: {"path": str(value)} if isinstance(value, Path) else {"status": value}
                                        for url, value in urls.items()}))
        self.env["SYNC_XSH_OFFLINE_URLS"] = self.xsh_env["SYNC_XSH_OFFLINE_URLS"] = str(fixtures)

    def usr_hook_release(self, members: dict[str, bytes]) -> Path:
        archive = self.root / "release" / f"usr-hook-{self.triple}.tar.xz"
        archive.parent.mkdir(exist_ok=True)
        with tarfile.open(archive, "w:xz") as bundle:
            for name, data in members.items():
                info = tarfile.TarInfo(name)
                info.size, info.mode = len(data), 0o644
                bundle.addfile(info, io.BytesIO(data))
        pin = self.root / "usr-hook.pin.json"
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        tag = "usr-hook-release-" + "b" * 40
        pin.write_text(json.dumps({"schema": 1, "repository": "joshuarli/usr", "tag": tag, "assets": {
            self.triple: {"name": archive.name, "size": archive.stat().st_size, "sha256": digest}}}))
        self.env["USR_HOOK_PIN"] = self.xsh_env["USR_HOOK_PIN"] = str(pin)
        self.serve({f"https://github.com/joshuarli/usr/releases/download/{tag}/{archive.name}": archive})
        return archive

    def test_usr_hook_download_and_staging(self):
        program = b"#!/bin/sh\nprintf 'usr-hook 0.2.0\\n'\n"
        stem = f"usr-hook-{self.triple}"
        cases = (({stem: program, "THIRD-PARTY-NOTICES.txt": b"notices\n"}, 0, "is current"),
                 ({stem: program, "THIRD-PARTY-NOTICES.txt": b"n\n", "extra": b""}, 1, "must contain exactly"),
                 ({stem: b"#!/bin/sh\necho nope\n", "THIRD-PARTY-NOTICES.txt": b"n\n"}, 1, "the release binary does not run"),
                 ({stem: program, "THIRD-PARTY-NOTICES.txt": b"notices\n"}, 1, "served sha256"),
                 ({stem: program, "THIRD-PARTY-NOTICES.txt": b"notices\n"}, 1, "bytes, pinned"),
                 ({stem: program, "THIRD-PARTY-NOTICES.txt": b"notices\n"}, 1, "served more than the pinned"))
        for members, status, detail in cases:
            self.reset_home()
            archive = self.usr_hook_release(members)
            pinned = archive.read_bytes()
            checksum = hashlib.sha256(pinned).hexdigest()
            if detail == "served sha256":
                archive.write_bytes(pinned[:-1] + b"\0")
            if detail == "bytes, pinned":
                archive.write_bytes(pinned[:-1])
            if detail == "served more than the pinned":
                archive.write_bytes(pinned + b"\0")
            if status == 0:
                broken = self.root / "home/.local/share/buildlib/cache/usr-hook" / checksum
                broken.mkdir(parents=True)
                (broken / "usr-hook").write_text("#!/bin/sh\nexit 3\n")
                (broken / "usr-hook").chmod(0o755)
                (broken / "stale").write_text("stale\n")
            result = self.sync_with(self.fixture.executor, "tools", "usr-hook", "--json", status=status)
            cache = self.root / "home/.local/share/buildlib/cache/usr-hook"
            tree = xsh_prepared.tree(cache, self.root)
            report = re.sub(r"/usr-hook/\.[^/]+/", "/usr-hook/<stage>/", result.stdout.splitlines()[-1])
            tasks = json.loads(report)["tasks"]
            self.assertIn(detail, tasks[0]["detail"])
            served = archive.read_bytes()
            tasks[0]["detail"] = (
                tasks[0]["detail"].replace(self.triple, "<target>").replace(checksum, "<pinned-sha256>")
                .replace(checksum[:12], "<pinned-short-sha256>")
                .replace(hashlib.sha256(served).hexdigest(), "<served-sha256>")
                .replace(f"served {len(served)} bytes", "served <served-size> bytes")
                .replace(f"pinned {len(pinned)}", "pinned <pinned-size>")
            )
            progress = [line.replace(self.triple, "<target>") for line in result.stdout.splitlines()[:-1]]
            self.fixture.check((tasks, progress, {path.replace(checksum, "<pinned-sha256>"): state for path, state in tree.items()}))

    def test_usr_hook_refusals(self):
        def foreign():
            self.pin_usr_hook()
            launcher = self.root / "home/.local/bin/usr-hook"
            launcher.parent.mkdir(parents=True)
            launcher.write_text("#!/bin/sh\n")

        def invalid():
            self.pin_usr_hook()
            pin = self.root / "usr-hook.pin.json"
            pin.write_text(json.dumps(dict(json.loads(pin.read_text()), schema=2)))

        for prepare, detail in ((foreign, "is not a sync-managed symlink"), (invalid, "unsupported schema")):
            self.reset_home()
            prepare()
            tasks = self.report(self.fixture.executor, "usr-hook", status=1)
            self.fixture.check(tasks)
            self.assertEqual(tasks[0]["state"], "failed")
            self.assertIn(detail, tasks[0]["detail"])

    def test_missing_asset_failure_and_tolerance(self):
        document = json.loads(self.lock.read_text())
        del document["tools"]["fd"]["assets"][self.triple]
        other = "x86_64-unknown-linux-musl" if "darwin" in self.triple else "aarch64-apple-darwin"
        document["tools"]["fd"]["assets"][other] = {"name": f"fd-{other}.tar.xz", "size": 1, "sha256": "0" * 64}
        self.lock.write_text(json.dumps(document))
        for tolerate, status, state in (("", 1, "failed"), ("tool:fd", 0, "tolerated")):
            self.env["SYNC_TOLERATE"] = self.xsh_env["SYNC_TOLERATE"] = tolerate
            self.reset_home()
            tasks = self.report(self.fixture.executor, "fd", "gluon", status=status)
            tasks[0]["detail"] = tasks[0]["detail"].replace(other, "<other-target>").replace(self.triple, "<target>")
            self.fixture.check(tasks)
            self.assertEqual([task["state"] for task in tasks], [state, "applied"])
            self.assertIn("tools.lock.json has no fd asset", tasks[0]["detail"])

    def test_disabled_and_unported_tools_fail_without_python(self):
        switches = json.loads((self.root / "harnesses.json").read_text())
        (self.root / "harnesses.json").write_text(json.dumps(dict(switches, codex=False)))
        result = self.sync_with(self.fixture.executor, "tools", "codex", status=1)
        detail = result.stderr.splitlines()[-1]
        self.fixture.check(detail)
        self.assertEqual(detail, "sync: disabled in harnesses.json: codex")
        if self.fixture.executor == "xsh":
            refusal = self.sync_with(self.fixture.executor, "tools", "unported-example", status=2)
            self.assertIn("does not support tool:unported-example", refusal.stderr)
        self.assertFalse((self.root / "home/.local/bin").exists())

    @unittest.skipUnless(sys.platform == "darwin", "mactop installs its app only on macOS")
    def test_bare_tools_attempts_the_macos_app_tools(self):
        (self.root / "host/alpine").mkdir(parents=True)
        (self.root / "host/alpine/tools-server.txt").write_text("fd\nmactop\n")
        self.assertEqual(sorted(task["name"] for task in self.report(self.fixture.executor, status=1)), ["tool:fd", "tool:mactop"])
        self.assertFalse((self.root / "home/Applications").exists())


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


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshHomeIntegrationTests(XshHomeFixture):
    """`sync plan`, `doctor`, `apply` and `bridge` through the public launcher, checked against recorded observations."""

    PLAN_TARGET = "aarch64-apple-darwin"

    def setUp(self):
        super().setUp()
        self.fixture = xsh_prepared.Fixture(self, self.root)
        self._script("bin/uname", '#!/bin/sh\ncase "$1" in -m) echo arm64 ;; *) echo Darwin ;; esac\n')
        if self.triple != self.PLAN_TARGET:
            lock = json.loads(self.lock.read_text())
            for tool in lock["tools"].values():
                asset = tool["assets"][self.triple]
                tool["assets"][self.PLAN_TARGET] = {**asset, "name": asset["name"].replace(self.triple, self.PLAN_TARGET)}
            self.lock.write_text(json.dumps(lock))

    def observe(self, *args: str, status: int = 0, with_home: bool = True,
                with_stderr: bool = False) -> list[dict[str, str]]:
        from typing import cast

        result = self.sync_with(self.fixture.executor, *args, status=status)
        output = xsh_prepared.host_text(result.stdout)
        if (self.root / "bin/uname").exists():
            output = output.replace(self.triple, self.PLAN_TARGET)
        tasks: list[dict[str, str]] = []
        if "--json" in args:
            lines = output.splitlines()
            report = json.loads(lines[-1])
            stdout = (lines[:-1], report)
            tasks = cast(list[dict[str, str]], report["tasks"])
        else:
            stdout = output
        observation: dict[str, object] = {"stdout": stdout}
        if with_home:
            observation["home"] = xsh_prepared.tree(self.root / "home", self.root, (".local/share/buildlib/cache", "Library"))
        if with_stderr:
            observation["stderr"] = result.stderr.splitlines()[-1:]
        self.fixture.check(observation)
        return tasks

    def test_plan_report(self):
        tasks = self.observe("plan", "--json")
        self.assertIn("links", [task["name"] for task in tasks])
        self.observe("plan", "--show-all")

    def test_plan_checks_a_current_reconciled_task(self):
        self.sync_with(self.fixture.executor, "tools", "fd")
        tasks = self.observe("plan", "--json", with_home=False)
        states = {task["name"]: task["state"] for task in tasks}
        self.assertEqual(states["tool:fd"], "check")

    def test_doctor_fails_on_unapplied_tasks_after_a_passing_legacy_doctor(self):
        self._script("dotfiles/doctor", "#!/bin/sh\nexit 0\n")
        self.observe("doctor", "--json", status=1)

    def test_plan_inspects_an_existing_zig_state(self):
        (self.root / "home/.local/state/dl/zig").mkdir(parents=True)
        tasks = self.observe("plan", "--json", with_home=False)
        self.assertIn("tool:zig", [task["name"] for task in tasks])

    def test_alpine_host_setup_from_the_host_root(self):
        if sys.platform != "linux" or (self.fixture.executor == "xsh" and self.fixture.recorded is None):
            self.skipTest("requires a Linux recording of host:alpine")
        (self.root / "bin/uname").unlink()

        def alpine(tasks: list[dict[str, str]]) -> tuple[str, str] | None:
            return {task["name"]: (task["state"], task["detail"]) for task in tasks}.get("host:alpine")

        self.assertIsNone(alpine(self.observe("plan", "--json")))
        (self.host_root / "etc/unbound").mkdir(parents=True)
        (self.host_root / "etc/os-release").write_text("ID=alpine\n")
        config = self.host_root / "etc/unbound/unbound.conf"
        config.write_text("server:\n")
        self._script("bin/unbound-checkconf", f'#!/bin/sh\n[ "$1" = "{config}" ]\n')
        self.assertEqual(alpine(self.observe("plan", "--json")), ("check", "Unbound config valid"))

    def test_bridge_report(self):
        self.switch(pi=False, claude=False)
        self.observe("bridge", "--json")
        self.observe("bridge", "--show-all")

    def test_bridge_applies_mail_registration(self):
        self.switch(pi=False, codex=False, command_code=False, claude=True)
        tasks = self.observe("bridge", "--json")
        self.assertEqual([task["state"] for task in tasks], ["current", "current", "applied"])
        self.assertTrue((self.root / "home/.claude.json").is_file())

    def test_doctor_report(self):
        self._script("dotfiles/doctor", (SOURCE.parents[1] / "dotfiles/doctor").read_text())
        self._script("bin/readlink", '#!/bin/sh\n'
                     'if [ "$#" -eq 1 ] && [ "$1" = /private/var/select/sh ]; then\n'
                     '    printf "%s\\n" /bin/bash\n'
                     'else\n'
                     '    PATH=/usr/bin:/bin:/usr/sbin:/sbin exec readlink "$@"\n'
                     'fi\n')
        self.observe("doctor", "--json", status=1, with_stderr=True)

    def desktop(self) -> None:
        self.env["DL_PROFILE"] = self.xsh_env["DL_PROFILE"] = "desktop"
        self.switch(**{name: True for name in json.loads((self.root / "harnesses.json").read_text())})
        settings = self.root / "dotfiles/base/.pi/agent/settings.json"
        settings.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(SOURCE.parents[1] / "dotfiles/base/.pi/agent/settings.json", settings)

    def test_desktop_plan_with_every_switch_on(self):
        self.desktop()
        tasks = self.observe("plan", "--json")
        states = {task["name"]: task["detail"] for task in tasks}
        self.assertEqual(states["claude-mcp"], "sync: Claude worker bridge: Pi SDK worker dependency is not installed")
        self.assertEqual(states["pi-mcp"], "sync: Pi worker bridge: Pi SDK worker dependency is not installed")
        self.observe("plan", "--show-all")

    def test_desktop_plan_reports_a_disabled_bridge(self):
        self.desktop()
        self.switch(pi_subagent_bridge=False)
        tasks = self.observe("plan", "--json")
        details = {task["name"]: task["detail"] for task in tasks}
        self.assertEqual((details["claude-mcp"], details["pi-mcp"]), ("bridge absent (disabled)", "bridge absent (disabled)"))

    @unittest.skipIf(xsh_prepared.recording(), "the XSH desktop inventory assertion does not use a fixture")
    @unittest.skipUnless(sys.platform == "darwin", "the desktop profile installs the macOS app tools on macOS")
    def test_desktop_apply_attempts_every_default_tool_on_macos(self):
        self.desktop()
        result = self.sync_with(self.fixture.executor, "apply", status=1)
        self.assertNotIn("does not support", result.stderr)
        tasks = {line.split()[1]: line.split(None, 2)[2] for line in result.stdout.splitlines() if line.startswith(("  failed ", "  applied ", "  blocked "))}
        for tool in ("mactop", "view", "ghostty-custom"):
            self.assertEqual(tasks[f"tool:{tool}"], f"RuntimeError: install {tool} skipped: " + ("no prerelease found" if tool == "ghostty-custom" else "no release found"))
        self.assertFalse((self.root / "home/Applications").exists())
        self.assertFalse((self.root / "home/Library/LaunchAgents/com.mactop.plist").exists())

if __name__ == "__main__":
    unittest.main()
