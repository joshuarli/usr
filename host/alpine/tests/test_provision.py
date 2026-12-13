"""Provisioner graph shape, managed-file ownership, key checks and the check-before-change guarantee."""

from __future__ import annotations

import contextlib
import hashlib
import io
import json
import os
import selectors
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import provision  # noqa: E402
import ctrs_release  # noqa: E402
from buildlib.dag import Graph, Probe, Task  # noqa: E402

ROOT = Path(__file__).resolve().parents[3]
SCRATCH = ROOT / ".work" / "tmp"
RUNNER_CACHE = os.environ.get("BUILDLIB_CACHE") or str(
    Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "laputa-buildlib")


def scratch() -> Path:
    SCRATCH.mkdir(parents=True, exist_ok=True)
    return Path(tempfile.mkdtemp(dir=SCRATCH, prefix="alpine-provision-"))


def context(mode: str, arch: str = "x86_64") -> provision.Context:
    facts = "flags: constant_tsc nonstop_tsc\n" if arch == "x86_64" else ""
    cpu = provision.Cpu(**provision.tuning_query("cpuinfo", arch=arch, text=facts))
    return provision.Context(mode, provision.User("josh", 1000, 1000, Path("/home/josh")), arch, cpu, "")


class GraphShape(unittest.TestCase):
    def names(self, mode: str, arch: str = "x86_64") -> list[str]:
        return [task.name for task in provision.graph(context(mode, arch)).order()]

    def before(self, order: list[str], first: str, then: str) -> None:
        self.assertLess(order.index(first), order.index(then), f"{first} must run before {then}")

    def test_server_graph_has_no_desktop_tasks(self) -> None:
        names = self.names("server")
        for task in ("packages", "sysctl", "boot-config", "cpu-policy", "kernel-modules", "tools", "tailscale", "sudo-shim",
                     "ctrs"):
            self.assertIn(task, names)
        for task in ("desktop-packages", "dwl", "ghostty", "seat", "bridge"):
            self.assertNotIn(task, names)

    def test_desktop_graph_layers_on_server(self) -> None:
        self.assertLess(set(self.names("server")), set(self.names("desktop")))

    def test_dependency_order(self) -> None:
        order = self.names("desktop")
        self.before(order, "apk-index", "packages")
        self.before(order, "packages", "clang-config")
        self.before(order, "packages", "boot-config")
        self.before(order, "doas", "sudo-shim")
        self.before(order, "kernel-modules", "sysctl")
        self.before(order, "install-mode", "dotfiles")
        self.before(order, "dotfiles", "tools")
        self.before(order, "rustup", "tools")
        self.before(order, "tools", "login-hook")
        self.before(order, "packages", "ctrs")
        self.before(order, "dwl", "seat")
        self.assertEqual(order[-1], "tailscale")

    def test_microcode_ships_for_both_x86_vendors(self) -> None:
        specs = provision.packages(context("server"))
        self.assertIn("amd-ucode", specs)
        self.assertIn("intel-ucode", specs)
        self.assertNotIn("amd-ucode", provision.packages(context("server", "aarch64")))

    def test_failed_probe_command_is_a_failed_check(self) -> None:
        def broken() -> Probe:
            raise RuntimeError("su exited 1")

        task = provision.guarded(Task("t", (), broken, lambda: None, broken))
        self.assertEqual(task.probe(), Probe(False, "RuntimeError: su exited 1"))
        self.assertEqual(task.verify(), Probe(False, "RuntimeError: su exited 1"))


class CheckoutPreflight(unittest.TestCase):
    def test_recognizes_a_checkout_with_the_xsh_executor(self) -> None:
        user = context("desktop").user
        SCRATCH.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=SCRATCH) as directory:
            checkout = Path(directory)
            (checkout / "tools/sync").mkdir(parents=True)
            (checkout / "sync").touch()
            (checkout / "tools/sync/sync.xsh").touch()
            with (
                mock.patch.object(provision, "USR", checkout),
                mock.patch.object(provision.os, "geteuid", return_value=0),
                mock.patch.object(provision, "os_release", return_value={"ID": "alpine"}),
                mock.patch.object(provision, "repository_refusal", return_value=None),
                mock.patch.object(provision, "read", side_effect={
                    Path("/etc/apk/repositories"): "",
                    Path("/proc/mounts"): "/dev/root / xfs rw 0 0",
                    Path("/etc/shadow"): f"{user.name}:$fixture:",
                    Path("/proc/cpuinfo"): "",
                }.get),
                mock.patch.object(provision, "run", side_effect=[
                    subprocess.CompletedProcess([], 0, "x86_64\n"),
                    subprocess.CompletedProcess([], 0, "false\n"),
                ]),
                mock.patch.object(provision, "resolve_user", return_value=user),
                mock.patch.object(provision, "ensure_reflink"),
                mock.patch.object(provision, "as_user", return_value=subprocess.CompletedProcess(
                    [], 0, provision.USR_URL + "\n")),
                mock.patch.object(provision, "ok", return_value=False),
                mock.patch.object(provision, "list_file", return_value=["pi"]),
            ):
                self.assertEqual(provision.preflight("server", user.name).user, user)


class CheckBeforeChange(unittest.TestCase):
    def test_any_conflict_stops_before_the_first_apply(self) -> None:
        applied: list[str] = []
        tasks = [
            Task("first", (), lambda: Probe(False, "pending"), lambda: applied.append("first"), lambda: Probe(True)),
            Task("later", ("first",), lambda: Probe(False, "foreign file", conflict=True),
                 lambda: applied.append("later"), lambda: Probe(True)),
        ]
        with mock.patch.object(provision, "preflight", return_value=context("server")), \
                mock.patch.object(provision, "graph", return_value=Graph(tasks)), \
                mock.patch("sys.stdout"), mock.patch("sys.stderr"):
            self.assertEqual(provision.apply("server", "josh", False), 1)
        self.assertEqual(applied, [])

    def test_clean_plan_applies_in_dependency_order(self) -> None:
        applied: list[str] = []
        state = {"first": False, "later": False}

        def task(name: str, needs: tuple[str, ...]) -> Task:
            return Task(name, needs, lambda: Probe(state[name]), lambda: (applied.append(name), state.update({name: True})) and None,
                        lambda: Probe(state[name]))

        with mock.patch.object(provision, "preflight", return_value=context("server", "aarch64")), \
                mock.patch.object(provision, "graph", return_value=Graph([task("later", ("first",)), task("first", ())])), \
                mock.patch.object(provision, "reboot_needed", return_value=""), \
                mock.patch("sys.stdout"):
            self.assertEqual(provision.apply("server", "josh", False), 0)
        self.assertEqual(applied, ["first", "later"])


class ManagedFiles(unittest.TestCase):
    def setUp(self) -> None:
        self.dir = scratch()
        self.addCleanup(shutil.rmtree, self.dir)

    def test_missing_file_is_pending(self) -> None:
        managed = provision.Managed(self.dir / "absent", 0o644, rendered=b"x\n")
        self.assertEqual(managed.probe(), Probe(False, f"{self.dir / 'absent'} is missing"))

    def test_foreign_content_is_a_conflict(self) -> None:
        target = self.dir / "home-session.sh"
        target.write_text("echo unmanaged\n")
        result = provision.Managed(target, 0o644, source=provision.HERE / "config/profile.sh").probe()
        self.assertTrue(result.conflict)
        self.assertIn("was not installed by home", result.detail)

    def test_older_committed_version_is_an_update(self) -> None:
        source = provision.HERE / "config/profile.sh"
        revs = subprocess.run(["git", "-C", str(ROOT), "log", "--format=%H", "--", str(source.relative_to(ROOT))],
                              capture_output=True, text=True, check=True).stdout.split()
        older = next((subprocess.run(["git", "-C", str(ROOT), "show", f"{rev}:{source.relative_to(ROOT)}"],
                                     capture_output=True, check=True).stdout for rev in revs[1:]), None)
        if older is None or older == source.read_bytes():
            self.skipTest("config/profile.sh has no distinct older version")
        target = self.dir / "home-session.sh"
        target.write_bytes(older)
        result = provision.Managed(target, 0o644, source=source).probe()
        self.assertFalse(result.conflict)
        self.assertFalse(result.current)
        self.assertIn("older version", result.detail)

    def test_matching_content_needs_root_ownership(self) -> None:
        target = self.dir / "conf"
        target.write_bytes(b"x\n")
        target.chmod(0o644)
        result = provision.Managed(target, 0o644, rendered=b"x\n").probe()
        self.assertEqual(result.current, os.geteuid() == 0)
        self.assertFalse(result.conflict)

    def test_symlink_is_a_conflict(self) -> None:
        target = self.dir / "link"
        target.symlink_to(self.dir / "elsewhere")
        self.assertTrue(provision.Managed(target, 0o644, rendered=b"x\n").probe().conflict)


class SudoShim(unittest.TestCase):
    def test_forwards_arguments_to_doas(self) -> None:
        shim = provision.HERE / "config" / "sudo"
        with tempfile.TemporaryDirectory() as tmp:
            fake = Path(tmp) / "doas"
            args = Path(tmp) / "args"
            fake.write_text(f"#!/bin/sh\nprintf '%s\\n' \"$@\" > '{args}'\n")
            fake.chmod(0o755)
            env = {**os.environ, "PATH": tmp + os.pathsep + os.environ.get("PATH", "")}
            subprocess.run(["/bin/sh", str(shim), "-n", "apk", "add", "curl"], env=env, check=True)
            self.assertEqual(args.read_text().splitlines(), ["-n", "apk", "add", "curl"])

    def test_verify_checks_doas_not_only_the_file(self) -> None:
        task = next(t for t in provision.graph(context("server")).order() if t.name == "sudo-shim")
        with mock.patch.object(provision.Managed, "probe", return_value=Probe(True)), \
                mock.patch.object(provision, "user_ok", return_value=False):
            self.assertFalse(task.verify().current)
        with mock.patch.object(provision.Managed, "probe", return_value=Probe(True)), \
                mock.patch.object(provision, "user_ok", return_value=True):
            self.assertTrue(task.verify().current)


class ToolLaunchers(unittest.TestCase):
    """Every launcher of every default server tool must exist; a missing one reselects exactly its tool."""

    def setUp(self) -> None:
        self.dir = scratch()
        self.addCleanup(shutil.rmtree, self.dir)
        self.home = self.dir / "home"
        (self.home / ".local/bin").mkdir(parents=True)
        user = provision.User("fixture", os.getuid(), os.getgid(), self.home)
        self.ctx = provision.Context("server", user, "x86_64", context("server").cpu, "")
        env = {**os.environ, "HOME": str(self.home), "XDG_STATE_HOME": str(self.dir / "state"),
               "BUILDLIB_CACHE": RUNNER_CACHE}
        self.env = env

        def as_user(_user: provision.User, script: str, *, check: bool = True) -> subprocess.CompletedProcess[str]:
            return subprocess.run(["/bin/sh", "-c", script], env=env, cwd=self.home, text=True, capture_output=True, check=check)

        patcher = mock.patch.object(provision, "as_user", as_user)
        patcher.start()
        self.addCleanup(patcher.stop)
        tools = as_user(user, provision.sync_cmd(self.ctx, "list", profile=True)).stdout.split()
        out = as_user(user, provision.sync_cmd(self.ctx, f"launchers {' '.join(tools)}")).stdout
        self.launchers = {line.split()[0]: line.split()[1:] for line in out.splitlines() if line.strip()}
        self.launchers.pop("agy", None)
        for names in self.launchers.values():
            for name in names:
                path = self.home / ".local/bin" / name
                if name == "python3":
                    path.symlink_to(sys.executable)
                    continue
                path.write_text("#!/bin/sh\nexit 0\n")
                path.chmod(0o755)

    def test_unusable_sync_is_an_error_not_an_empty_profile(self) -> None:
        silent = self.dir / "silent-sh"
        silent.mkdir()
        (silent / "sh").write_text("#!/bin/sh\nexit 0\n")
        (silent / "sh").chmod(0o755)
        self.env["PATH"] = f"{silent}{os.pathsep}{self.env['PATH']}"
        with self.assertRaisesRegex(RuntimeError, "printed no tools"):
            provision.missing_tools(self.ctx)

    def test_complete_profile_needs_nothing(self) -> None:
        self.assertIn("shuck", self.launchers)
        self.assertEqual(provision.missing_tools(self.ctx), [])

    def test_each_missing_launcher_selects_its_tool(self) -> None:
        for tool, names in self.launchers.items():
            for name in names:
                with self.subTest(tool=tool, launcher=name):
                    path = self.home / ".local/bin" / name
                    path.rename(self.dir / "removed")
                    try:
                        self.assertEqual(provision.missing_tools(self.ctx), [tool])
                    finally:
                        (self.dir / "removed").rename(path)


@unittest.skipUnless(shutil.which("ssh-keygen"), "ssh-keygen is required")
class GithubKeyMatch(unittest.TestCase):
    def setUp(self) -> None:
        self.dir = scratch()
        self.addCleanup(shutil.rmtree, self.dir)

    def keygen(self, name: str, kind: str = "ed25519", passphrase: str = "", comment: str = "original") -> Path:
        path = self.dir / name
        subprocess.run(["ssh-keygen", "-q", "-t", kind, "-N", passphrase, "-f", str(path), "-C", comment],
                       stdin=subprocess.DEVNULL, check=True)
        return path

    def pub(self, name: str, text: str) -> Path:
        path = self.dir / name
        path.write_text(text)
        return path

    def test_comments_are_ignored(self) -> None:
        key = self.keygen("github")
        material = " ".join(Path(f"{key}.pub").read_text().split()[:2])
        self.assertTrue(provision.public_key_matches(key, Path(f"{key}.pub")))
        self.assertTrue(provision.public_key_matches(key, self.pub("bare.pub", material + "\n")))
        self.assertTrue(provision.public_key_matches(key, self.pub("other.pub", material + " a different comment\n")))
        bare = self.keygen("nocomment", comment="")
        self.assertTrue(provision.public_key_matches(bare, Path(f"{bare}.pub")))

    def test_mismatches_are_refused(self) -> None:
        key = self.keygen("github")
        other = self.keygen("other")
        kind, material = Path(f"{key}.pub").read_text().split()[:2]
        flipped = material[:-1] + ("B" if material[-1] == "A" else "A")
        rsa = self.keygen("rsa", "rsa")
        encrypted = self.keygen("encrypted", passphrase="secret")
        self.assertFalse(provision.public_key_matches(key, Path(f"{other}.pub")))
        self.assertFalse(provision.public_key_matches(key, self.pub("tampered.pub", f"{kind} {flipped}\n")))
        self.assertFalse(provision.public_key_matches(rsa, Path(f"{key}.pub")))
        self.assertFalse(provision.public_key_matches(encrypted, Path(f"{encrypted}.pub")))
        self.assertFalse(provision.public_key_matches(key, self.pub("garbage.pub", "not a public key\n")))
        self.assertFalse(provision.public_key_matches(key, self.pub("empty.pub", "")))


class DesktopChecks(unittest.TestCase):
    """The verifier checks an optional tool only when the installed profile includes it."""

    def names(self, tools: str) -> set[str]:
        listed = subprocess.CompletedProcess([], 0, stdout=tools, stderr="")
        with mock.patch.object(provision, "as_user", return_value=listed):
            return {name for name, _ in provision.checks(context("desktop", "aarch64"))}

    def test_player_is_checked_only_when_listed(self) -> None:
        self.assertNotIn("player reports version", self.names("ffmpeg ghostty"))
        self.assertNotIn("player shared libraries resolve", self.names("ffmpeg ghostty"))
        self.assertLessEqual({"player reports version", "player shared libraries resolve"}, self.names("ffmpeg player"))


class BuildVersionCommands(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = scratch()
        self.addCleanup(shutil.rmtree, self.directory)
        self.build = self.directory / "build"
        self.build.mkdir()
        self.bin = self.directory / "bin"
        self.bin.mkdir()
        self.home = self.directory / "home"
        self.home.mkdir()
        self.env = {**os.environ, "HOME": str(self.home), "TMPDIR": str(self.directory),
                    "PATH": f"{self.bin}:{os.environ.get('PATH', '/usr/bin:/bin')}"}
        self.stub("apk", "printf '%s\\n' x86_64\n")

    def stub(self, name: str, body: str) -> None:
        path = self.bin / name
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def run_version(self, name: str) -> subprocess.CompletedProcess[str]:
        script = self.build / f"{name}.sh"
        shutil.copy(ROOT / "host" / "alpine" / "build" / script.name, script)
        return subprocess.run(["sh", str(script), "--version"], env=self.env, text=True, capture_output=True)

    def test_release_feed_failure_does_not_return_partial_tag(self) -> None:
        for name, tag in (("ghostty", "release-abc"), ("helium", "helium-123")):
            with self.subTest(name=name):
                feed = f'<entry>\n<updated>2026-01-01</updated>\n<link href="https://example/releases/tag/{tag}"\n</entry>\n'
                self.stub("curl", f"cat <<'EOF'\n{feed}EOF\nexit 7\n")
                result = self.run_version(name)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertNotIn(tag, result.stdout)
                self.stub("curl", f"cat <<'EOF'\n{feed}EOF\n")
                result = self.run_version(name)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), tag)

    def test_dwl_version_requires_all_build_inputs(self) -> None:
        config = self.directory / "config"
        config.mkdir()
        (config / "dwl.h").write_text("configuration\n")
        missing = self.run_version("dwl")
        self.assertNotEqual(missing.returncode, 0, missing.stdout)
        (config / "dwl-relative-tags.patch").write_text("patch\n")
        result = self.run_version("dwl")
        self.assertEqual(result.returncode, 0, result.stderr)
        inputs = (self.build / "dwl.sh").read_bytes() + (config / "dwl.h").read_bytes() + (config / "dwl-relative-tags.patch").read_bytes()
        self.assertEqual(result.stdout.strip(), f"dwl 0.9-home.{hashlib.sha256(inputs).hexdigest()[:12]}")

    def test_dwl_interrupt_removes_staged_inputs_and_retains_signal(self) -> None:
        script = self.build / "dwl.sh"
        shutil.copy(ROOT / "host/alpine/build/dwl.sh", script)
        self.stub("cat", "printf 'ready\\n' >&2\nread held\n")
        child = subprocess.Popen(["sh", str(script), "--version"], env=self.env, stdin=subprocess.PIPE,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, start_new_session=True)
        try:
            if child.stderr is None:
                raise AssertionError("fixture stderr unavailable")
            with selectors.DefaultSelector() as selector:
                selector.register(child.stderr, selectors.EVENT_READ)
                self.assertTrue(selector.select(timeout=5), "fixture did not reach the input read")
            self.assertEqual(child.stderr.readline(), b"ready\n")
            os.killpg(child.pid, signal.SIGTERM)
            self.assertEqual(child.wait(timeout=5), -signal.SIGTERM)
            self.assertEqual(list(self.directory.glob("tmp.*")), [])
        finally:
            if child.poll() is None:
                os.killpg(child.pid, signal.SIGKILL)
                child.wait()
            if child.stdin is not None:
                child.stdin.close()
            if child.stderr is not None:
                child.stderr.close()


class EdgeRepositories(unittest.TestCase):
    edge = "https://dl-cdn.alpinelinux.org/alpine/edge"

    def test_edge_main_and_community_are_accepted(self) -> None:
        self.assertIsNone(provision.repository_refusal(f"# mirror\n{self.edge}/main\n{self.edge}/community/\n"))

    def test_stable_and_partial_repositories_are_refused(self) -> None:
        stable = "https://dl-cdn.alpinelinux.org/alpine/v3.25"
        for text, reason in (("", "empty"), (f"{stable}/main\n{stable}/community\n", "only edge"),
                             (f"{self.edge}/main\n{stable}/community\n", "only edge"),
                             (f"{self.edge}/main\n", "community")):
            refusal = provision.repository_refusal(text)
            self.assertIsNotNone(refusal, text)
            self.assertIn(reason, refusal or "", text)


class ReflinkHome(unittest.TestCase):
    def setUp(self) -> None:
        self.home = scratch()
        self.addCleanup(shutil.rmtree, self.home)

    def test_home_without_shared_extents_is_refused(self) -> None:
        unsupported = OSError(95, os.strerror(95))
        with mock.patch.object(provision.fcntl, "ioctl", side_effect=unsupported) as ioctl, \
                self.assertRaisesRegex(provision.Refusal, "ROOTFS=xfs MKFS_OPTS_ROOT='-m reflink=1'"):
            provision.ensure_reflink(self.home)
        self.assertEqual(ioctl.call_args.args[1], provision.FICLONE)
        self.assertEqual(list(self.home.iterdir()), [])

    def test_reflink_home_passes_and_leaves_nothing(self) -> None:
        with mock.patch.object(provision.fcntl, "ioctl", return_value=0):
            provision.ensure_reflink(self.home)
        self.assertEqual(list(self.home.iterdir()), [])


def zip_bytes(members: dict[str, bytes]) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, payload in members.items():
            archive.writestr(name, payload)
    return buffer.getvalue()


def tar_xz_bytes(members: dict[str, bytes]) -> bytes:
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:xz") as archive:
        for name, payload in members.items():
            entry = tarfile.TarInfo(name)
            entry.size, entry.mode = len(payload), 0o755
            archive.addfile(entry, io.BytesIO(payload))
    return buffer.getvalue()


ARCHIVERS = {"zip": zip_bytes, "tar.xz": tar_xz_bytes}


class CtrsEngine(unittest.TestCase):
    """The ctrs task installs the pinned engine, its OpenRC service, and the root docker launcher."""

    TAG = "release-" + "2" * 40
    TRIPLE = "x86_64-unknown-linux-musl"

    def setUp(self) -> None:
        self.dir = scratch()
        self.addCleanup(shutil.rmtree, self.dir)
        self.libexec = self.dir / "libexec/ctrs"
        self.service = self.dir / "init.d/ctrs"
        self.launcher = self.dir / "bin/docker"
        self.pin = self.dir / "ctrs.pin.json"
        self.requests: list[str] = []
        self.info = subprocess.CompletedProcess([], 0, stdout=provision.CTRS_DATA_DIR + "\n", stderr="")
        self.routes = self.release()
        self.ctx = context("server", "x86_64")
        for patcher in (
            mock.patch.object(provision, "CTRS_DIR", self.libexec),
            mock.patch.object(provision, "CTRS_SERVICE", self.service),
            mock.patch.object(provision, "CTRS_LAUNCHER", self.launcher),
            mock.patch.object(ctrs_release, "CTRS_PIN", self.pin),
            mock.patch.object(provision, "fetch_bytes", self.fetch),
            mock.patch.object(provision, "chown_root"),
            mock.patch.object(provision, "root_owned", return_value=True),
            mock.patch.object(provision, "run", self.fake_run),
            mock.patch.object(provision, "ok", return_value=True),
            mock.patch.object(provision, "member", return_value=True),
            mock.patch.object(provision, "as_user", lambda *args, **kwargs: self.info),
            mock.patch.object(provision.time, "sleep"),
            mock.patch("sys.stdout"),
        ):
            patcher.start()
            self.addCleanup(patcher.stop)

    def fetch(self, url: str) -> bytes:
        self.requests.append(url)
        if url not in self.routes:
            raise provision.URLError(f"no route {url}")
        return self.routes[url]

    def fake_run(self, args: list[str], **kwargs) -> subprocess.CompletedProcess[str]:
        shown = "ctrs\n" if args[:2] == ["rc-update", "show"] else ""
        return subprocess.CompletedProcess(args, 0, shown, "")

    def digest(self, payload: bytes) -> str:
        return hashlib.sha256(payload).hexdigest()

    def release(self, *, tag: str | None = None, binary: bytes = b"engine\n", init: bytes = b"agent\n",
                mismatch: str = "", form: str = "zip") -> dict[str, bytes]:
        """A pinned fake release of zip or tar.xz archives: served routes keyed by URL, with an optional digest mismatch."""
        tag = tag or self.TAG
        base = f"https://ctrs.test/releases/download/{tag}"
        binary_archive, init_archive = f"ctrs-{self.TRIPLE}.{form}", f"ctrs-init-{self.TRIPLE}.{form}"
        payloads = {binary_archive: ARCHIVERS[form]({f"ctrs-{self.TRIPLE}": binary}),
                    init_archive: ARCHIVERS[form]({f"ctrs-init-{self.TRIPLE}": init})}
        pin = {
            "schema": 1,
            "repo": "joshuarli/ctrs",
            "tag": tag,
            "release_url": base + "/",
            "targets": {self.TRIPLE: {
                "binary": {"archive": binary_archive, "sha256": self.digest(payloads[binary_archive])},
                "init": {"archive": init_archive, "sha256": self.digest(payloads[init_archive])},
            }},
            "guest": {"archive": "ctrs-guest-aarch64.tar.gz", "sha256": "0" * 64},
        }
        if mismatch == "sums":
            pin["targets"][self.TRIPLE]["init"]["sha256"] = "1" * 64
        self.pin.write_text(json.dumps(pin))
        sums = "".join(f"{self.digest(payload)}  {name}\n" for name, payload in payloads.items())
        self.routes = {f"{base}/SHA256SUMS": sums.encode()}
        self.routes.update({f"{base}/{name}": payload for name, payload in payloads.items()})
        if mismatch == "archive":
            self.routes[f"{base}/{init_archive}"] = ARCHIVERS[form]({f"ctrs-init-{self.TRIPLE}": b"tampered\n"})
        return self.routes

    def task(self) -> Task:
        return provision.ctrs_task(self.ctx)

    def run_task(self) -> list[tuple[str, str]]:
        packages = Task("packages", (), lambda: Probe(True, "installed"), lambda: None, lambda: Probe(True, "installed"))
        results = Graph([provision.guarded(packages), provision.guarded(self.task())]).run(jobs=1)
        return [(result.name, result.state) for result in results if result.name == "ctrs"]

    def test_probe_reports_the_missing_engine(self) -> None:
        self.assertEqual(provision.ctrs_binaries(provision.ctrs_release_for(self.ctx)),
                         Probe(False, f"{self.libexec} is empty"))
        self.assertEqual(self.task().probe(), Probe(False, f"{self.libexec} is empty"))

    def test_apply_installs_the_pinned_engine_and_a_rerun_requests_nothing(self) -> None:
        self.assertEqual(self.run_task(), [("ctrs", "applied")])
        self.assertEqual((self.libexec / "ctrs").read_bytes(), b"engine\n")
        self.assertEqual((self.libexec / "ctrs-init").read_bytes(), b"agent\n")
        self.assertEqual(stat.S_IMODE((self.libexec / "ctrs").stat().st_mode), 0o755)
        self.assertEqual(stat.S_IMODE((self.libexec / "ctrs-init").stat().st_mode), 0o755)
        self.assertEqual((self.libexec / "release").read_text(),
                         provision.ctrs_release_for(self.ctx).record() + "\n")
        self.assertEqual(self.service.read_bytes(), (provision.HERE / "services/ctrs").read_bytes())
        self.assertEqual(self.launcher.read_bytes(), provision.CTRS_LAUNCHER_SOURCE.read_bytes())
        self.assertTrue(self.requests[0].endswith("/SHA256SUMS"))
        self.requests.clear()
        self.assertEqual(self.run_task(), [("ctrs", "current")])
        self.assertEqual(self.requests, [])

    def test_a_tar_xz_pin_replaces_a_zip_install_of_the_same_tag(self) -> None:
        self.assertEqual(self.run_task(), [("ctrs", "applied")])
        self.release(binary=b"xz engine\n", init=b"xz agent\n", form="tar.xz")
        self.assertIn(f"holds {self.TAG}, not the pinned {self.TAG}", self.task().probe().detail)
        self.assertEqual(self.run_task(), [("ctrs", "applied")])
        self.assertEqual((self.libexec / "ctrs").read_bytes(), b"xz engine\n")
        self.assertEqual((self.libexec / "ctrs-init").read_bytes(), b"xz agent\n")
        self.assertEqual(stat.S_IMODE((self.libexec / "ctrs-init").stat().st_mode), 0o755)
        self.assertIn(f"ctrs-init-{self.TRIPLE}.tar.xz=", (self.libexec / "release").read_text())
        self.requests.clear()
        self.assertEqual(self.run_task(), [("ctrs", "current")])
        self.assertEqual(self.requests, [])

    def test_tampered_archive_is_refused_and_keeps_the_installed_engine(self) -> None:
        self.assertEqual(self.run_task(), [("ctrs", "applied")])
        before = (self.libexec / "ctrs").read_bytes()
        self.release(tag="release-" + "3" * 40, mismatch="archive")
        with self.assertRaisesRegex(RuntimeError, "not the pinned"):
            provision.install_ctrs(self.ctx)
        self.assertEqual((self.libexec / "ctrs").read_bytes(), before)
        self.assertEqual((self.libexec / "ctrs-init").read_bytes(), b"agent\n")

    def test_sha256sums_mismatch_is_refused_before_any_download(self) -> None:
        self.release(mismatch="sums")
        with self.assertRaisesRegex(RuntimeError, "SHA256SUMS does not list ctrs-init-.* with the pinned digest"):
            provision.install_ctrs(self.ctx)
        self.assertEqual([url.rsplit("/", 1)[-1] for url in self.requests], ["SHA256SUMS"])
        self.assertFalse(self.libexec.exists())

    def test_pin_errors_and_unpinned_targets_are_failed_probes(self) -> None:
        pin = json.loads(self.pin.read_text())
        pin["tag"] = "0" * 40
        self.pin.write_text(json.dumps(pin))
        self.assertIn("tag must be a release-<commit> prerelease", self.task().probe().detail)
        self.release()
        self.assertIn("pins no ctrs engine and agent for riscv64",
                      provision.ctrs_task(context("server", "riscv64")).probe().detail)

    def test_verify_proves_docker_info_reaches_the_ctrs_engine(self) -> None:
        self.assertEqual(self.run_task(), [("ctrs", "applied")])
        self.info = subprocess.CompletedProcess([], 0, stdout="/var/lib/docker\n", stderr="")
        failed = self.task().verify()
        self.assertFalse(failed.current)
        self.assertIn("does not reach the ctrs engine", failed.detail)
        self.info = subprocess.CompletedProcess([], 0, stdout=provision.CTRS_DATA_DIR + "\n", stderr="")
        passed = self.task().verify()
        self.assertTrue(passed.current)
        self.assertIn("docker info reached it as josh", passed.detail)

    def test_interrupted_install_resumes_instead_of_conflicting(self) -> None:
        self.assertEqual(self.run_task(), [("ctrs", "applied")])
        (self.libexec / "ctrs-init").unlink()
        result = self.task().probe()
        self.assertFalse(result.conflict)
        self.assertIn("ctrs-init is missing", result.detail)
        self.assertEqual(self.run_task(), [("ctrs", "applied")])
        self.assertEqual((self.libexec / "ctrs-init").read_bytes(), b"agent\n")

    def test_foreign_files_are_a_conflict(self) -> None:
        self.assertEqual(self.run_task(), [("ctrs", "applied")])
        self.service.write_text("#!/sbin/openrc-run\necho foreign\n")
        result = self.task().probe()
        self.assertTrue(result.conflict)
        self.assertIn("was not installed by home", result.detail)
        self.service.write_bytes((provision.HERE / "services/ctrs").read_bytes())
        (self.libexec / "release").unlink()
        result = self.task().probe()
        self.assertTrue(result.conflict)
        self.assertIn(f"{self.libexec} was not installed by home", result.detail)

    def test_root_launcher_runs_the_ctrs_client_with_the_linux_socket_and_footer(self) -> None:
        mock_dir = self.dir / "mock"
        mock_dir.mkdir()
        (mock_dir / "uname").write_text("#!/bin/sh\nprintf '%s\\n' Linux\n")
        (mock_dir / "uname").chmod(0o755)
        argv, host = self.dir / "argv", self.dir / "host"
        stub = mock_dir / "ctrs"
        stub.write_text(f"#!/bin/sh\nprintf '%s\\n' \"$@\" > '{argv}'\n"
                        f"printf '%s\\n' \"${{DOCKER_HOST-}}\" > '{host}'\n")
        stub.chmod(0o755)
        env = {**os.environ, "HOME": str(self.dir), "PATH": f"{mock_dir}:/usr/bin:/bin",
               "CTRS_BIN": str(stub), "DOCKER_HOST": "", "DOCKER_CONTEXT": ""}
        launched = subprocess.run(["/bin/sh", str(provision.CTRS_LAUNCHER_SOURCE), "--help"],
                                  env=env, capture_output=True, text=True, check=False)
        self.assertEqual(launched.returncode, 0)
        self.assertEqual(argv.read_text().splitlines(), ["client", "--help"])
        self.assertEqual(host.read_text().strip(), "unix:///run/ctrs/docker.sock")
        self.assertTrue(launched.stdout.rstrip().endswith(
            "Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"))
        self.assertIn("docker here is ctrs", launched.stdout)

    def test_the_service_records_its_upstream_revision(self) -> None:
        service = (provision.HERE / "services/ctrs").read_text().splitlines()
        self.assertEqual(service[0], "#!/sbin/openrc-run")
        self.assertRegex(service[1], r"joshuarli/ctrs examples/openrc/ctrs at [0-9a-f]{40}")
        body = "\n".join(service)
        self.assertIn('command_args="daemon"', body)
        self.assertIn('CTRS_SOCKET:=/run/ctrs/docker.sock', body)
        self.assertIn('CTRS_SOCKET_GROUP:=ctrs', body)


class UserDefault(unittest.TestCase):
    def test_an_empty_user_name_resolves_the_default_user(self) -> None:
        with mock.patch.dict(os.environ, {"USER_NAME": ""}), \
                mock.patch.object(provision, "apply", return_value=0) as apply, \
                mock.patch.object(provision, "verify", return_value=0) as verify, \
                mock.patch.object(provision, "preflight", side_effect=provision.Refusal("stop")) as preflight:
            with contextlib.redirect_stderr(io.StringIO()):
                provision.main(["apply", "server"])
                provision.main(["verify", "server"])
                provision.main(["plan", "server"])
        self.assertEqual(apply.call_args.args[1], "josh")
        self.assertEqual(verify.call_args.args[1], "josh")
        self.assertEqual(preflight.call_args.args[1], "josh")

    def test_a_set_user_name_is_kept(self) -> None:
        with mock.patch.dict(os.environ, {"USER_NAME": "ada"}), \
                mock.patch.object(provision, "apply", return_value=0) as apply:
            provision.main(["apply", "server"])
        self.assertEqual(apply.call_args.args[1], "ada")


class AuthKeyHandling(unittest.TestCase):
    KEY = "tskey-auth-kSECRET123-0123456789abcdef"

    def test_children_do_not_inherit_the_key(self) -> None:
        user = context("server").user
        seen = []

        def capture(args, **kwargs):
            seen.append(kwargs["env"])
            return subprocess.CompletedProcess(args, 0, "", "")

        with mock.patch.dict(os.environ, {"TS_AUTHKEY": self.KEY}), mock.patch.object(subprocess, "run", side_effect=capture):
            provision.as_user(user, "true")
            provision.run(["true"])
            provision.run(["true"], env={**os.environ, "USER_NAME": "josh"})
        self.assertEqual(len(seen), 3)
        for env in seen:
            self.assertIsNotNone(env)
            self.assertNotIn("TS_AUTHKEY", env)
        self.assertEqual(seen[2]["USER_NAME"], "josh")

    def test_tailscale_up_reads_the_key_from_a_private_file_not_argv(self) -> None:
        ctx = provision.Context("server", context("server").user, "x86_64", context("server").cpu, self.KEY)
        task = provision.tailscale_task(ctx)
        argvs = []
        files = []

        def fake_run(args, **kwargs):
            argvs.append(list(args))
            if args[:3] == ["tailscale", "status", "--json"]:
                return subprocess.CompletedProcess(args, 0, '{"BackendState": "NeedsLogin"}', "")
            for arg in args:
                if arg.startswith("--auth-key=file:"):
                    path = Path(arg.split("file:", 1)[1])
                    files.append((path.read_text(), stat.S_IMODE(path.stat().st_mode), path))
            return subprocess.CompletedProcess(args, 0, "", "")

        with mock.patch.object(provision, "run", side_effect=fake_run), \
                mock.patch.object(provision, "ensure_service"), \
                mock.patch.object(Path, "is_socket", return_value=True):
            task.apply()
        ups = [args for args in argvs if args[:2] == ["tailscale", "up"]]
        self.assertEqual(len(ups), 1)
        self.assertNotIn(self.KEY, " ".join(" ".join(args) for args in argvs))
        self.assertEqual([(text, mode) for text, mode, _ in files], [(self.KEY, 0o600)])
        self.assertFalse(files[0][2].exists())


if __name__ == "__main__":
    unittest.main()
