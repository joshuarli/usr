"""Differential tests of sync's host and kache tasks between Python sync and sync_host.xsh, on disposable homes."""

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
XSH = os.environ.get("SYNC_LINKS_XSH", "")
XSH_BUILDLIB = os.environ.get("SYNC_LINKS_XSH_BUILDLIB", "")
sys.path.insert(0, str(SOURCE))
import xsh_prepared  # noqa: E402
xsh_prepared.pin()
TAG = "release-" + "a" * 40

PYTHON_RUNNER = """
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import os
import main
root, ownership, platform, task, action = Path(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5], sys.argv[6]
env = dict(os.environ, DL_OWNED_FILE=ownership)
ctx = main.Context(root, Path(env["HOME"]), platform, "desktop", env)
calls = {"kache": (main.kache_status, main.kache_apply), "alpine": (main.alpine_status, main.alpine_apply),
         "mac": (main.mac_packages_status, main.mac_packages_apply)}[task]
try:
    if action == "status":
        probe = calls[0](ctx)
        print(f"{str(probe.current).lower()} {probe.detail}")
    else:
        calls[1](ctx)
        print("ok")
except Exception as exc:
    print(f"error: {type(exc).__name__}: {exc}")
"""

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


def snapshot(root: Path) -> dict[str, tuple[str, int, str]]:
    found: dict[str, tuple[str, int, str]] = {}
    for path in sorted(root.rglob("*")):
        relative = str(path.relative_to(root))
        if relative.endswith(".lock") or relative.startswith("usr/.work"):
            continue
        mode = path.lstat().st_mode & 0o777
        if path.is_symlink():
            found[relative] = ("symlink", 0, os.readlink(path))
        elif path.is_dir():
            found[relative] = ("dir", mode, "")
        else:
            data = path.read_bytes()
            text = data.decode(errors="replace").replace(str(root), "<ROOT>")
            if relative.endswith(".verified.json"):
                text = json.dumps(json.loads(text), sort_keys=True)
            found[relative] = ("file", mode, text if relative.endswith(("dl-owned", ".verified.json"))
                               else hashlib.sha256(data).hexdigest())
    return found


@unittest.skipUnless(XSH and XSH_BUILDLIB, "SYNC_LINKS_XSH and SYNC_LINKS_XSH_BUILDLIB select the XSH runtime")
class HostTaskTests(unittest.TestCase):
    maxDiff = None

    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        self.lanes = {lane: self.base / lane for lane in ("python", "xsh")}
        for lane in self.lanes.values():
            root = lane / "usr"
            for relative, text in (("dotfiles/base/.local/bin/setup-kache", SETUP_KACHE), ("host/setup-linux", SCRIPT),
                                   ("host/macos/setup-macos", SCRIPT)):
                (root / relative).parent.mkdir(parents=True, exist_ok=True)
                (root / relative).write_text(text)
                (root / relative).chmod(0o755)
            (lane / "home/.cargo/bin").mkdir(parents=True)
            (lane / "home/.local/state/sync").mkdir(parents=True)
        self.extra: dict[str, str] = {"FAKE_KACHE": "ok"}

    def rustup(self) -> None:
        for lane in self.lanes.values():
            program = lane / "home/.cargo/bin/rustup"
            program.write_text("#!/bin/sh\n")
            program.chmod(0o755)

    def each(self, change) -> None:
        for lane in self.lanes.values():
            change(lane / "home")

    def env(self, lane: Path) -> dict[str, str]:
        env = {key: value for key, value in os.environ.items() if not key.startswith(("XDG_", "CARGO_HOME", "KACHE"))}
        env.update(HOME=str(lane / "home"), PATH=f"{lane / 'bin'}:/usr/bin:/bin", TMPDIR=str(lane / "tmp"), SYNC_HOST_ROOT=str(lane / "host"))
        env.update({key: value.replace("<HOME>", str(lane / "home")) for key, value in self.extra.items()})
        (lane / "tmp").mkdir(exist_ok=True)
        return env

    def step(self, task: str, action: str, platform: str = "linux") -> str:
        outputs = self.run_lanes(task, action, platform)
        self.assertEqual(outputs[0], outputs[1])
        self.assertEqual(snapshot(self.lanes["python"]), snapshot(self.lanes["xsh"]))
        return outputs[0][0].splitlines()[-1]

    def run_lanes(self, task: str, action: str, platform: str = "linux") -> list[tuple[str, str]]:
        outputs = []
        for name, lane in self.lanes.items():
            ownership = str(lane / "home/.local/state/sync/dl-owned")
            root = str(lane / "usr")
            env = self.env(lane)
            if name == "python":
                argv = [sys.executable, "-s", "-c", PYTHON_RUNNER, str(SOURCE), root, ownership, platform, task, action]
            else:
                env["XSH_MODULE_PATH"] = f"{XSH_BUILDLIB}:{SOURCE}"
                argv = [XSH, str(SOURCE / "test_host_driver.xsh"), "--", root, ownership, platform, task, action]
            result = subprocess.run(argv, env=env, cwd=lane, capture_output=True, encoding="utf-8", timeout=60, check=False)
            self.assertEqual(result.returncode, 0, result.stderr)
            outputs.append((result.stdout.replace(str(lane), "<LANE>"), result.stderr.replace(str(lane), "<LANE>")))
        return outputs

    def test_kache_installs_records_and_reports_current(self) -> None:
        self.rustup()
        self.assertEqual(self.step("kache", "status"), "false kache missing")
        self.assertEqual(self.step("kache", "apply"), "ok")
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        manifest = json.loads((self.lanes["xsh"] / "home/.local/state/sync/dl-owned.verified.json").read_text())
        self.assertEqual(set(manifest["entries"]), {str(self.lanes["xsh"] / "home/.cargo/bin/kache")})
        self.assertEqual(self.step("kache", "apply"), "ok")
        self.assertEqual(self.step("kache", "status", "darwin"), "true kache installed")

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
            self.each(change)
            self.assertEqual(self.step("kache", "status"), expected)
        self.each(lambda home: (home / record).write_text(
            f"{TAG}\n" + "".join(f"{hashlib.sha256((home / '.cargo/bin' / name).read_bytes()).hexdigest()}  {name}\n"
                                 for name in ("kache", "kache-engine"))))
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        self.each(lambda home: (home / ".cargo/bin/kache-engine").write_text("changed\n"))
        self.assertEqual(self.step("kache", "status"), "false kache-engine does not match the kache release record")
        self.each(lambda home: (home / ".cargo/bin/kache-engine").unlink())
        self.assertEqual(self.step("kache", "status"), "false kache-engine is missing")

    def test_kache_refuses_a_foreign_or_modified_binary(self) -> None:
        self.rustup()

        def foreign(home: Path) -> None:
            (home / ".cargo/bin/kache").write_text("#!/bin/sh\n")
            (home / ".cargo/bin/kache").chmod(0o755)

        self.each(foreign)
        self.assertEqual(self.step("kache", "status"), "true kache installed outside sync; left unmanaged")
        self.assertIn("refusing to adopt pre-existing or modified kache", self.step("kache", "apply"))
        self.each(lambda home: (home / ".cargo/bin/kache").unlink())
        self.step("kache", "apply")
        self.each(lambda home: (home / ".cargo/bin/kache").write_text("#!/bin/sh\necho modified\n"))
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

        self.each(relabel)
        self.assertEqual(self.step("kache", "status"), "true kache installed outside sync; left unmanaged")
        self.assertIn("refusing to adopt pre-existing or modified kache", self.step("kache", "apply"))
        self.each(lambda home: (home / manifest).unlink())
        self.each(lambda home: (home / ".cargo/bin/kache").unlink())
        self.assertEqual(self.step("kache", "apply"), "ok")
        self.each(lambda home: (home / ".local/state/sync/dl-owned").write_text(""))
        self.assertEqual(self.step("kache", "status"), "true kache installed")
        self.assertIn("refusing to adopt pre-existing or modified kache", self.step("kache", "apply"))

    def test_kache_unmanaged_binary_must_be_executable(self) -> None:
        self.each(lambda home: (home / ".cargo/bin/kache").write_text("#!/bin/sh\n"))
        self.assertEqual(self.step("kache", "status"), "false kache installed outside sync; left unmanaged")

    def test_kache_setup_failures(self) -> None:
        self.assertEqual(self.step("kache", "apply", "darwin"), "ok")
        self.each(lambda home: [path.unlink() for path in (home / ".cargo/bin").glob("*")])
        self.each(lambda home: (home / ".local/state/sync/dl-owned").unlink())
        self.each(lambda home: (home / ".local/state/sync/dl-owned.verified.json").unlink())
        self.assertEqual(self.step("kache", "apply"), "error: RuntimeError: rustup is required for kache, and "
                         "~/.cargo/config.toml runs cargo through kache; install rustup, then rerun sync")
        self.rustup()
        for mode, expected in (("fail", "error: RuntimeError: kache setup failed with status 3"),
                               ("noop", "error: RuntimeError: kache setup did not install a regular executable: <LANE>/home/.cargo/bin/kache"),
                               ("symlink", "error: RuntimeError: kache setup did not install a regular executable: <LANE>/home/.cargo/bin/kache")):
            self.extra["FAKE_KACHE"] = mode
            self.assertEqual(self.step("kache", "apply"), expected)
            self.each(lambda home: [path.unlink() for path in (home / ".cargo/bin").glob("*") if path.name != "rustup"])
        self.extra["FAKE_KACHE"] = "ok"
        self.assertEqual(self.step("kache", "apply", "darwin"), "ok")

    def test_kache_paths_and_overrides(self) -> None:
        self.rustup()
        self.extra["CARGO_HOME"] = "relative/cargo"
        self.assertEqual(self.step("kache", "status"), "error: ValueError: CARGO_HOME must be an absolute path")
        self.extra["CARGO_HOME"] = "/opt/cargo"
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
        for lane in self.lanes.values():
            config = lane / "host/etc/unbound/unbound.conf"
            config.parent.mkdir(parents=True)
            config.write_text("server:\n")
            validator = lane / "host/usr/sbin/unbound-checkconf"
            validator.parent.mkdir(parents=True)
            validator.write_text('#!/bin/sh\n[ "$1" = "$SYNC_HOST_ROOT/etc/unbound/unbound.conf" ] || exit 9\nexit "${FAKE_STATUS:-0}"\n')
            validator.chmod(0o755)
        self.assertEqual(self.step("alpine", "status"), "false Unbound config invalid")
        del self.extra["FAKE_STATUS"]
        self.assertEqual(self.step("alpine", "status"), "true Unbound config valid")

    def test_relative_host_root_is_refused_without_the_launcher(self) -> None:
        self.extra["SYNC_HOST_ROOT"] = "host"
        python, xsh = (stdout.splitlines()[-1] for stdout, _ in self.run_lanes("alpine", "status"))
        self.assertEqual(python, "error: ValueError: SYNC_HOST_ROOT must be an absolute path")
        self.assertEqual(xsh, "error: SYNC_HOST_ROOT must be an absolute path")


if __name__ == "__main__":
    unittest.main()
