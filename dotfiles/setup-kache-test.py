#!/usr/bin/env python3
"""setup-kache records verified binary digests and reinstalls when they no longer match."""

import hashlib
import io
import shutil
import shlex
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "base/.local/bin/setup-kache"
TAG = "release-" + "a" * 40

FAKE_KACHE = """#!/bin/sh
case "$1" in
    --version) echo "kache 9.9.9" ;;
    doctor) echo '{"issues": 0}'; echo "doctor:${RUSTUP_TOOLCHAIN-}" >> "$FIXTURE/toolchains" ;;
esac
"""
FAKE_CURL = """#!/bin/sh
out=
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        -*) shift ;;
        *) url=$1; shift ;;
    esac
done
echo "$url" >> "$FIXTURE/requests"
case "$url" in
    */releases.atom) cat "$FIXTURE/releases.atom" ;;
    *) cp "$FIXTURE/assets/${url##*/}" "$out" ;;
esac
"""
FAKE_RUSTUP = """#!/bin/sh
case "$1" in
    toolchain) echo "nightly-2026-09-15-host" ;;
    run) RUSTUP_TOOLCHAIN=$2; export RUSTUP_TOOLCHAIN; shift 2; exec "$@" ;;
esac
"""
FAKE_UNAME = """#!/bin/sh
case "$1" in
    -s) echo Linux ;;
    -m) echo x86_64 ;;
esac
"""
FAKE_CARGO = """#!/bin/sh
if [ "$1" = build ]; then
    echo "probe:${RUSTUP_TOOLCHAIN-}" >> "$FIXTURE/toolchains"
    mkdir -p target/debug
    printf '#!/bin/sh\\n' > target/debug/kache_probe
    chmod +x target/debug/kache_probe
fi
"""


# A Linux uname keeps setup-kache off its macOS Homebrew rustup lookup, which uses fixed paths.
TRIPLE = "x86_64-unknown-linux-musl-static"


class SetupKacheRecord(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="setup-kache-test-")
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name)
        self.home = root / "home"
        self.fixture = root / "fixture"
        fakes = root / "bin"
        for directory in (self.home, self.fixture / "assets", fakes):
            directory.mkdir(parents=True)
        for name, body in (("curl", FAKE_CURL), ("rustup", FAKE_RUSTUP), ("cargo", FAKE_CARGO), ("uname", FAKE_UNAME), ("rustc", "#!/bin/sh\necho 'host: x86_64-unknown-linux-musl'\n")):
            (fakes / name).write_text(body, encoding="utf-8")
            (fakes / name).chmod(0o755)
        sums = []
        for name in ("kache", "kache-engine"):
            member = f"{name}-{TRIPLE}"
            buffer = io.BytesIO()
            with zipfile.ZipFile(buffer, "w") as archive:
                info = zipfile.ZipInfo(member)
                info.external_attr = 0o755 << 16
                archive.writestr(info, FAKE_KACHE + f"# {name}\n")
            (self.fixture / "assets" / f"{member}.zip").write_bytes(buffer.getvalue())
            sums.append(f"{hashlib.sha256(buffer.getvalue()).hexdigest()}  {member}.zip\n")
        (self.fixture / "assets/SHA256SUMS").write_text("".join(sums), encoding="utf-8")
        self.env = {
            "HOME": str(self.home),
            "PATH": f"{self.home / '.cargo/bin'}:{fakes}:/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": str(root),
            "FIXTURE": str(self.fixture),
        }
        self.cargo_bin = self.home / ".cargo/bin"

    def run_script(self, *args):
        return subprocess.run(["sh", str(SCRIPT), *args], env=self.env, stdin=subprocess.DEVNULL,
                              capture_output=True, text=True, check=False, timeout=10)

    def fake(self, name, body):
        path = Path(self.temp.name) / "bin" / name
        path.write_text(body, encoding="utf-8")
        path.chmod(0o755)

    def run_in(self, cwd, *args, **env):
        (self.fixture / "toolchains").unlink(missing_ok=True)
        result = subprocess.run(["sh", str(SCRIPT), "--version", TAG, *args], env={**self.env, **env}, cwd=cwd,
                                stdin=subprocess.DEVNULL, capture_output=True, text=True, check=False, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        runs = (self.fixture / "toolchains").read_text(encoding="utf-8").split()
        return result.stdout, runs

    def checkout(self, body, subdir="src"):
        root = Path(self.temp.name) / "checkout"
        (root / subdir).mkdir(parents=True)
        if body is not None:
            (root / "rust-toolchain.toml").write_text(body, encoding="utf-8")
        return root / subdir

    def test_verifies_under_the_channel_the_checkout_pins(self):
        cwd = self.checkout('[toolchain]\nchannel = "nightly-2026-10-20" # pinned\ncomponents = ["rust-src"]\n')
        stdout, runs = self.run_in(cwd)
        self.assertIn("verified under nightly-2026-10-20", stdout)
        self.assertEqual(runs, ["doctor:nightly-2026-10-20", "doctor:nightly-2026-10-20", "probe:nightly-2026-10-20"])

    def test_pin_in_single_quotes_is_read(self):
        cwd = self.checkout("[toolchain]\nchannel = 'nightly-2026-10-21'\n")
        stdout, _ = self.run_in(cwd)
        self.assertIn("verified under nightly-2026-10-21", stdout)

    def test_explicit_toolchain_beats_the_checkout_pin(self):
        cwd = self.checkout('[toolchain]\nchannel = "nightly-2026-10-20"\n')
        stdout, runs = self.run_in(cwd, "--nightly", "nightly-2026-08-01")
        self.assertIn("verified under nightly-2026-08-01", stdout)
        self.assertEqual(set(runs), {"doctor:nightly-2026-08-01", "probe:nightly-2026-08-01"})
        stdout, _ = self.run_in(cwd, KACHE_NIGHTLY="nightly-2026-08-02")
        self.assertIn("verified under nightly-2026-08-02", stdout)

    def test_default_is_the_current_pin_without_a_checkout_pin(self):
        cwd = self.checkout(None)
        stdout, runs = self.run_in(cwd)
        self.assertIn("verified under nightly-2026-11-09", stdout)
        self.assertEqual(set(runs), {"doctor:nightly-2026-11-09", "probe:nightly-2026-11-09"})

    def test_failed_release_feed_is_not_accepted(self):
        self.fake("curl", '#!/bin/sh\nprintf "<entry><updated>2026</updated><link href=\"x/releases/tag/release-a\" /></entry>\n"\nexit 47\n')
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("ready, verified", result.stdout)

    def test_failed_installed_version_does_not_publish_record(self):
        member = f"kache-{TRIPLE}"
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, "w") as archive:
            archive.writestr(member, FAKE_KACHE.replace('echo "kache 9.9.9" ;;',
                                                       'echo "kache 9.9.9"; exit 47 ;;'))
        asset = self.fixture / "assets" / f"{member}.zip"
        asset.write_bytes(buffer.getvalue())
        sums = self.fixture / "assets/SHA256SUMS"
        lines = sums.read_text(encoding="utf-8").splitlines()
        lines[0] = f"{hashlib.sha256(buffer.getvalue()).hexdigest()}  {member}.zip"
        sums.write_text("\n".join(lines) + "\n", encoding="utf-8")
        result = self.run_script("--version", TAG)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.cargo_bin / ".kache-release").exists())
        self.assertNotIn("ready, verified", result.stdout)

    def test_failed_later_version_calls_stop_setup(self):
        for failing_call in (2, 3):
            with self.subTest(failing_call=failing_call):
                count = self.fixture / "version-count"
                count.unlink(missing_ok=True)
                member = f"kache-{TRIPLE}"
                body = FAKE_KACHE.replace('echo "kache 9.9.9" ;;',
                    f'case "$0" in */cargo) exit 0 ;; esac; '
                    f'n=0; [ ! -f "$FIXTURE/version-count" ] || n=$(cat "$FIXTURE/version-count"); '
                    f'n=$((n + 1)); echo "$n" > "$FIXTURE/version-count"; '
                    f'echo "kache 9.9.9"; [ "$n" -ne {failing_call} ] ;;')
                buffer = io.BytesIO()
                with zipfile.ZipFile(buffer, "w") as archive:
                    archive.writestr(member, body)
                (self.fixture / "assets" / f"{member}.zip").write_bytes(buffer.getvalue())
                sums = self.fixture / "assets/SHA256SUMS"
                lines = sums.read_text(encoding="utf-8").splitlines()
                lines[0] = f"{hashlib.sha256(buffer.getvalue()).hexdigest()}  {member}.zip"
                sums.write_text("\n".join(lines) + "\n", encoding="utf-8")
                result = self.run_script("--version", TAG, "--force")
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("ready, verified", result.stdout)
                if failing_call == 2:
                    self.assertFalse((self.cargo_bin / ".kache-release").exists())

    def test_failed_key_insertion_stops_setup(self):
        self.fake("awk", '#!/bin/sh\ncase "$2" in line=rustdoc*) exit 47 ;; esac\nexec /usr/bin/awk "$@"\n')
        result = self.run_script("--version", TAG)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("ready, verified", result.stdout)

    def test_failed_version_does_not_remove_binary(self):
        self.cargo_bin.mkdir(parents=True)
        for name in ("kache", "kache-engine"):
            with self.subTest(name=name):
                binary = self.cargo_bin / name
                binary.write_text('#!/bin/sh\n[ "$1" != --version ] || { echo "kache fake"; exit 1; }\n', encoding="utf-8")
                binary.chmod(0o755)
                result = self.run_script("uninstall")
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(binary.exists())
                self.assertNotIn("uninstalled.", result.stdout)
                binary.unlink()

    def test_failed_checksum_does_not_publish_record(self):
        checksum = shutil.which("sha256sum", path="/usr/bin:/bin:/usr/sbin:/sbin")
        if checksum is None:
            self.fail("sha256sum is required for the checksum fixture")
        self.fake("sha256sum", '#!/bin/sh\ncase "$*" in *unpack*|*/bin/kache*) exit 1 ;; esac\n'
                  f'exec {shlex.quote(checksum)} "$@"\n')
        result = self.run_script("--version", TAG)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.cargo_bin / ".kache-release").exists())
        self.assertNotIn("ready, verified", result.stdout)

    def test_failed_strip_preserves_config_and_reports_failure(self):
        cfg = self.home / ".cargo/config.toml"
        cfg.parent.mkdir(parents=True)
        original = '[profile.release]\nopt-level = 3\n[build]\nrustc-wrapper = "kache"\n'
        cfg.write_text(original, encoding="utf-8")
        self.fake("awk", "#!/bin/sh\nexit 2\n")
        result = self.run_script("uninstall")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(cfg.read_text(encoding="utf-8"), original)
        self.assertNotIn("uninstalled.", result.stdout)

    def test_strip_preserves_unrelated_config(self):
        for original, expected in (
            ('[profile.release]\nopt-level = 3\n', '[profile.release]\nopt-level = 3\n'),
            ('[build]\nrustc-wrapper = "kache"\n', ''),
            ('[build]\nrustc-wrapper = "kache"\njobs = 4\n[env]\nHOST_CC = "kache cc"\n[profile.release]\nopt-level = 3\n',
             '[build]\njobs = 4\n[profile.release]\nopt-level = 3\n'),
        ):
            cfg = self.home / ".cargo/config.toml"
            cfg.parent.mkdir(parents=True, exist_ok=True)
            cfg.write_text(original, encoding="utf-8")
            result = self.run_script("uninstall")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(cfg.read_text(encoding="utf-8"), expected)

    def test_help_examples(self):
        for args in (["-h"], ["uninstall", "-h"]):
            result = subprocess.run(["sh", str(SCRIPT), *args], env=self.env,
                                    capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("\nExamples:\n", result.stdout)
            examples = [line for line in result.stdout.splitlines() if line.startswith("  setup-kache ")]
            self.assertTrue(examples)
            for example in examples:
                for word in example.split()[1:]:
                    if word.startswith("-"):
                        self.assertIn(word, result.stdout.split("Examples:")[0])

    def setup_kache(self):
        (self.fixture / "requests").unlink(missing_ok=True)
        result = subprocess.run(["sh", str(SCRIPT), "--version", TAG], env=self.env, stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        requests = self.fixture / "requests"
        return requests.read_text(encoding="utf-8").split() if requests.exists() else []

    def expected_record(self):
        return "".join([f"{TAG}\n"] + [
            f"{hashlib.sha256((self.cargo_bin / name).read_bytes()).hexdigest()}  {name}\n"
            for name in ("kache", "kache-engine")
        ])

    def test_record_lists_installed_digests_and_detects_replacement(self):
        self.assertTrue(any(url.endswith(".zip") for url in self.setup_kache()))
        record = self.cargo_bin / ".kache-release"
        self.assertEqual(record.read_text(encoding="utf-8"), self.expected_record())

        self.assertFalse(any(url.endswith(".zip") for url in self.setup_kache()))

        (self.cargo_bin / "kache").write_text(FAKE_KACHE + "# replaced\n", encoding="utf-8")
        self.assertTrue(any(url.endswith(".zip") for url in self.setup_kache()))
        self.assertIn("# kache\n", (self.cargo_bin / "kache").read_text(encoding="utf-8"))
        self.assertEqual(record.read_text(encoding="utf-8"), self.expected_record())

    def test_cargo_shim_links_only_cargo_to_kache_and_uninstall_removes_it(self):
        self.setup_kache()
        shim_dir = self.home / ".local/lib/kache/cargo-shim"
        self.assertEqual(sorted(path.name for path in shim_dir.iterdir()), ["cargo"])
        self.assertEqual((shim_dir / "cargo").resolve(), (self.cargo_bin / "kache").resolve())
        result = subprocess.run(["sh", str(SCRIPT), "uninstall"], env=self.env, stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(shim_dir.exists())


if __name__ == "__main__":
    unittest.main()
