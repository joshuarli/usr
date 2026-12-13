"""sync_host.xsh host and kache tasks on disposable homes, replayed against fixtures recorded from Python sync."""

import hashlib
import json
import subprocess
import sys
import tempfile
import unittest
from collections.abc import Callable
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import xsh_prepared  # noqa: E402
XSH, XSH_BUILDLIB = xsh_prepared.runtime()
TAG = "release-" + "a" * 40
NEWER = "release-" + "b" * 40
FEED = "https://github.com/joshuarli/kache/releases.atom"
SKIPPED = ("usr/.work", "home/.local/state/sync/dl-owned.lock")


SETUP_KACHE = """#!/bin/sh
set -eu
bin="${CARGO_HOME:-$HOME/.cargo}/bin"
echo "setup-kache $FAKE_KACHE"
case "$FAKE_KACHE" in
  fail) exit 3 ;;
  noop) exit 0 ;;
esac
mkdir -p "$bin"
rm -f "$bin/kache" "$bin/kache-engine"
if [ "$FAKE_KACHE" = symlink ]; then
  printf '#!/bin/sh\\n' > "$bin/real"
  chmod 755 "$bin/real"
  ln -s real "$bin/kache"
  exit 0
fi
printf '#!/bin/sh\\necho kache\\n' > "$bin/kache"
printf '#!/bin/sh\\n' > "$bin/kache-engine"
chmod 755 "$bin/kache" "$bin/kache-engine"
{
  echo "release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  for name in kache kache-engine; do
    printf '%s  %s\\n' "$( (sha256sum "$bin/$name" 2>/dev/null || shasum -a 256 "$bin/$name") | cut -d' ' -f1)" "$name"
  done
} > "$bin/.kache-release"
"""

SCRIPT = """#!/bin/sh
echo "$0 $*"
exit "${FAKE_STATUS:-0}"
"""


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class HostTaskTests(unittest.TestCase):
    maxDiff = None

    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        self.lane = self.base / "lane"
        root = self.lane / "usr"
        for relative, text in (("dotfiles/base/.local/bin/setup-kache", SETUP_KACHE), ("host/setup-linux", SCRIPT),
                               ("host/macos/setup-macos", SCRIPT)):
            (root / relative).parent.mkdir(parents=True, exist_ok=True)
            (root / relative).write_text(text)
            (root / relative).chmod(0o755)
        (self.lane / "home/.cargo/bin").mkdir(parents=True)
        (self.lane / "home/.local/state/sync").mkdir(parents=True)
        self.extra: dict[str, str] = {"FAKE_KACHE": "ok"}
        self.fixture = xsh_prepared.Fixture(self, self.lane)

    def rustup(self) -> None:
        program = self.lane / "home/.cargo/bin/rustup"
        program.write_text("#!/bin/sh\n")
        program.chmod(0o755)

    def edit(self, change: Callable[[Path], object]) -> None:
        change(self.lane / "home")

    def env(self) -> dict[str, str]:
        extra = {key: type(value)(value.replace("<HOME>", str(self.lane / "home")).replace("<LANE>", str(self.lane))) for key, value in self.extra.items()}
        return xsh_prepared.environment(self.lane, {"SYNC_HOST_ROOT": str(self.lane / "host"), **extra}, PATH=f"{self.lane / 'bin'}:/usr/bin:/bin")

    def step(self, task: str, action: str, platform: str = "linux") -> str:
        stdout, stderr = self.run_task(task, action, platform)
        self.fixture.check({"stdout": stdout, "stderr": stderr, "tree": xsh_prepared.tree(self.lane, self.lane, SKIPPED)})
        return stdout.splitlines()[-1]

    def run_task(self, task: str, action: str, platform: str = "linux") -> tuple[str, str]:
        ownership = str(self.lane / "home/.local/state/sync/dl-owned")
        root = str(self.lane / "usr")
        env = self.env()
        env["XSH_MODULE_PATH"] = f"{XSH_BUILDLIB}:{SOURCE}"
        argv = [XSH, str(SOURCE / "test_host_driver.xsh"), "--", root, ownership, platform, task, action]
        result = subprocess.run(argv, env=env, cwd=self.lane, capture_output=True, encoding="utf-8", timeout=60, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.replace(str(self.lane), "<LANE>"), result.stderr.replace(str(self.lane), "<LANE>")

    def test_kache_installs_records_and_reports_current(self) -> None:
        self.rustup()
        self.assertEqual(self.step("kache", "status"), "false kache missing")
        self.assertEqual(self.step("kache", "apply"), "ok")
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        manifest = json.loads((self.lane / "home/.local/state/sync/dl-owned.verified.json").read_text())
        self.assertEqual(set(manifest["entries"]), {str(self.lane / "home/.cargo/bin/kache")})
        self.assertEqual(self.step("kache", "apply"), "ok")
        self.assertEqual(self.step("kache", "status", "darwin"), "true kache installed")

    def publish(self, *tags: str, status: int = 200) -> None:
        urls = self.lane / "offline-urls.json"
        feed = self.lane / "feed.atom"
        feed.write_text("<feed>" + "".join(
            f'<entry><updated>2026-01-{10 + index:02d}T00:00:00Z</updated>'
            f'<link rel="alternate" href="https://github.com/joshuarli/kache/releases/tag/{tag}"/></entry>'
            for index, tag in enumerate(tags)) + "</feed>")
        urls.write_text(json.dumps({FEED: {"path": str(feed), "status": status}}))

    def test_kache_moves_to_a_newer_release(self) -> None:
        self.rustup()
        self.publish(TAG)
        self.assertEqual(self.step("kache", "apply"), "ok")
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        self.publish(TAG, NEWER)
        self.assertEqual(self.step("kache", "status"), f"false kache {TAG} is behind {NEWER}")
        script = self.lane / "usr/dotfiles/base/.local/bin/setup-kache"
        script.write_text(SETUP_KACHE.replace(TAG, NEWER))
        self.assertEqual(self.step("kache", "apply"), "ok")
        self.assertEqual((self.lane / "home/.cargo/bin/.kache-release").read_text().splitlines()[0], NEWER)
        self.assertEqual(self.step("kache", "status"), "true kache installed")

    def test_kache_stays_current_unless_the_release_feed_names_another_release(self) -> None:
        self.rustup()
        self.assertEqual(self.step("kache", "apply"), "ok")
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        self.publish(NEWER, status=503)
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        self.publish("nightly-2026-09-15")
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        self.publish(NEWER, TAG)
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        self.publish(TAG, NEWER)
        self.extra["KACHE_VERSION"] = TAG
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        self.extra["KACHE_VERSION"] = NEWER
        self.assertEqual(self.step("kache", "status"), f"false kache {TAG} is behind {NEWER}")

    def test_kache_release_record_must_vouch_for_both_binaries(self) -> None:
        self.rustup()
        self.step("kache", "apply")
        record = ".cargo/bin/.kache-release"
        cases = (
            (lambda home: (home / record).unlink(), "false kache release record missing"),
            (lambda home: (home / record).write_text("release-short\n"), "false kache release record has no release tag"),
            (lambda home: (home / record).write_text(f"{TAG}\n"), "false kache release record lists no digest for kache"),
        )
        for change, expected in cases:
            self.edit(change)
            self.assertEqual(self.step("kache", "status"), expected)
        self.edit(lambda home: (home / record).write_text(
            f"{TAG}\n" + "".join(f"{hashlib.sha256((home / '.cargo/bin' / name).read_bytes()).hexdigest()}  {name}\n"
                                 for name in ("kache", "kache-engine"))))
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        self.edit(lambda home: (home / ".cargo/bin/kache-engine").write_text("changed\n"))
        self.assertEqual(self.step("kache", "status"), "false kache-engine does not match the kache release record")
        self.edit(lambda home: (home / ".cargo/bin/kache-engine").unlink())
        self.assertEqual(self.step("kache", "status"), "false kache-engine is missing")

    def test_kache_refuses_a_foreign_or_modified_binary(self) -> None:
        self.rustup()

        def foreign(home: Path) -> None:
            (home / ".cargo/bin/kache").write_text("#!/bin/sh\n")
            (home / ".cargo/bin/kache").chmod(0o755)

        self.edit(foreign)
        self.assertEqual(self.step("kache", "status"), "true kache installed outside sync; left unmanaged")
        self.assertIn("refusing to adopt pre-existing or modified kache", self.step("kache", "apply"))
        self.edit(lambda home: (home / ".cargo/bin/kache").unlink())
        self.step("kache", "apply")
        self.edit(lambda home: (home / ".cargo/bin/kache").write_text("#!/bin/sh\necho modified\n"))
        self.assertEqual(self.step("kache", "status"), "true kache installed outside sync; left unmanaged")
        self.assertIn("refusing to adopt pre-existing or modified kache", self.step("kache", "apply"))

    def test_kache_ownership_proof_needs_record_and_kind(self) -> None:
        self.rustup()
        self.step("kache", "apply")
        manifest = ".local/state/sync/dl-owned.verified.json"

        def relabel(home: Path) -> None:
            value = json.loads((home / manifest).read_text())
            for entry in value["entries"].values():
                entry["kind"] = "F"
            (home / manifest).write_text(json.dumps(value))

        self.edit(relabel)
        self.assertEqual(self.step("kache", "status"), "true kache installed outside sync; left unmanaged")
        self.assertIn("refusing to adopt pre-existing or modified kache", self.step("kache", "apply"))
        self.edit(lambda home: (home / manifest).unlink())
        self.edit(lambda home: (home / ".cargo/bin/kache").unlink())
        self.assertEqual(self.step("kache", "apply"), "ok")
        self.edit(lambda home: (home / ".local/state/sync/dl-owned").write_text(""))
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        self.assertIn("refusing to adopt pre-existing or modified kache", self.step("kache", "apply"))

    def test_kache_unmanaged_binary_must_be_executable(self) -> None:
        self.edit(lambda home: (home / ".cargo/bin/kache").write_text("#!/bin/sh\n"))
        self.assertEqual(self.step("kache", "status"), "false kache installed outside sync; left unmanaged")

    def test_kache_setup_failures(self) -> None:
        self.assertEqual(self.step("kache", "apply", "darwin"), "ok")
        self.edit(lambda home: [path.unlink() for path in (home / ".cargo/bin").glob("*")])
        self.edit(lambda home: (home / ".local/state/sync/dl-owned").unlink())
        self.edit(lambda home: (home / ".local/state/sync/dl-owned.verified.json").unlink())
        self.assertEqual(self.step("kache", "apply"), "error: RuntimeError: rustup is required for kache, and "
                         "~/.cargo/config.toml runs cargo through kache; install rustup, then rerun sync")
        self.rustup()
        for mode, expected in (("fail", "error: RuntimeError: kache setup failed with status 3"),
                               ("noop", "error: RuntimeError: kache setup did not install a regular executable: <LANE>/home/.cargo/bin/kache"),
                               ("symlink", "error: RuntimeError: kache setup did not install a regular executable: <LANE>/home/.cargo/bin/kache")):
            self.extra["FAKE_KACHE"] = mode
            self.assertEqual(self.step("kache", "apply"), expected)
            self.edit(lambda home: [path.unlink() for path in (home / ".cargo/bin").glob("*") if path.name != "rustup"])
        self.extra["FAKE_KACHE"] = "ok"
        self.assertEqual(self.step("kache", "apply", "darwin"), "ok")

    def test_kache_paths_and_overrides(self) -> None:
        self.rustup()
        self.extra["CARGO_HOME"] = "relative/cargo"
        self.assertEqual(self.step("kache", "status"), "error: ValueError: CARGO_HOME must be an absolute path")
        self.extra["CARGO_HOME"] = "<LANE>/opt/cargo"
        self.assertEqual(self.step("kache", "apply"), "error: ValueError: managed kache must be installed beneath HOME")
        self.extra["CARGO_HOME"] = "<HOME>/cargo"
        self.assertEqual(self.step("kache", "apply"), "ok")
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        del self.extra["CARGO_HOME"]
        self.extra["KACHE"] = "<HOME>/elsewhere/kache"
        self.assertEqual(self.step("kache", "status"), "false kache missing")
        self.assertEqual(self.step("kache", "apply"),
                         "error: RuntimeError: KACHE override differs from the managed kache install path")

    def test_host_setup_scripts(self) -> None:
        self.assertEqual(self.step("alpine", "apply"), "ok")
        self.assertEqual(self.step("mac", "apply", "darwin"), "ok")
        self.extra["FAKE_STATUS"] = "4"
        self.assertEqual(self.step("alpine", "apply"), "error: RuntimeError: Alpine host setup failed with status 4")
        self.assertEqual(self.step("mac", "apply", "darwin"), "error: RuntimeError: Homebrew setup failed with status 4")
        self.assertEqual(self.step("alpine", "status"), "false Alpine Unbound not configured")
        config = self.lane / "host/etc/unbound/unbound.conf"
        config.parent.mkdir(parents=True)
        config.write_text("server:\n")
        validator = self.lane / "host/usr/sbin/unbound-checkconf"
        validator.parent.mkdir(parents=True)
        validator.write_text('#!/bin/sh\n[ "$1" = "$SYNC_HOST_ROOT/etc/unbound/unbound.conf" ] || exit 9\nexit "${FAKE_STATUS:-0}"\n')
        validator.chmod(0o755)
        self.assertEqual(self.step("alpine", "status"), "false Unbound config invalid")
        del self.extra["FAKE_STATUS"]
        self.assertEqual(self.step("alpine", "status"), "true Unbound config valid")

    def fake_brew(self, location: str, tag: str) -> None:
        program = self.lane / location
        program.parent.mkdir(parents=True, exist_ok=True)
        program.write_text(f'#!/bin/sh\necho {tag} "$1 $2" >> "$HOME/brew-calls"\nexit "${{FAKE_STATUS:-0}}"\n')
        program.chmod(0o755)

    def brew_calls(self) -> list[str]:
        calls = (self.lane / "home/brew-calls").read_text().splitlines()
        self.fixture.check(calls)
        return calls

    def test_homebrew_is_looked_up_beneath_the_host_root_then_on_path(self) -> None:
        self.fake_brew("bin/brew", "path")
        self.assertEqual(self.step("mac", "status", "darwin"), "true Brewfile packages installed")
        self.assertEqual(self.brew_calls(), ["path bundle check"])
        self.fake_brew("host/usr/local/bin/brew", "usr-local")
        self.assertEqual(self.step("mac", "status", "darwin"), "true Brewfile packages installed")
        self.fake_brew("host/opt/homebrew/bin/brew", "opt")
        self.extra["FAKE_STATUS"] = "1"
        self.assertEqual(self.step("mac", "status", "darwin"), "false Brewfile packages missing")
        self.assertEqual(self.brew_calls(), ["path bundle check", "usr-local bundle check", "opt bundle check"])
        (self.lane / "host/opt/homebrew/bin/brew").unlink()
        (self.lane / "host/usr/local/bin/brew").unlink()
        (self.lane / "bin/brew").unlink()
        self.assertEqual(self.step("mac", "status", "darwin"), "false Homebrew absent")

    def test_relative_host_root_is_refused_without_the_launcher(self) -> None:
        self.extra["SYNC_HOST_ROOT"] = xsh_prepared.Unchecked("host")
        stdout, _ = self.run_task("alpine", "status")
        failure = stdout.splitlines()[-1].replace("error: ValueError: ", "error: ")
        self.fixture.check(failure)
        self.assertEqual(failure, "error: SYNC_HOST_ROOT must be an absolute path")

    @unittest.skipIf(xsh_prepared.updating(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self) -> None:
        source = xsh_prepared.FIXTURES / self.fixture.module / "HostTaskTests.test_kache_installs_records_and_reports_current.json"
        recorded = json.loads(source.read_text())[1]
        self.rustup()
        directory = self.base / "corrupted"
        directory.mkdir()

        def replays(observation: object) -> None:
            (directory / self.fixture.path.name).write_text(json.dumps([observation]))
            self.fixture = xsh_prepared.Fixture(self, self.lane, directory)
            self.step("kache", "apply")

        replays(recorded)
        entry = next(name for name, value in recorded["tree"].items() if value.startswith("file"))
        for corrupted in ({**recorded, "stdout": recorded["stdout"] + "x"}, {**recorded, "stderr": "x"},
                          {**recorded, "tree": {**recorded["tree"], "extra": "dir 755"}},
                          {**recorded, "tree": {name: value for name, value in recorded["tree"].items() if name != entry}},
                          {**recorded, "tree": {**recorded["tree"], entry: recorded["tree"][entry] + "0"}}):
            with self.assertRaises(self.failureException):
                replays(corrupted)


if __name__ == "__main__":
    unittest.main()
