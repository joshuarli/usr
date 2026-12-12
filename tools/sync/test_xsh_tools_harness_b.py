"""The XSH Antigravity, Muse, fx, agent-desktop and Ghostty Custom installers, offline, replayed against fixtures recorded from Python sync."""

from __future__ import annotations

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
import unittest
from pathlib import Path
from typing import Any, Callable, override

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import test_xsh_tools_release as release  # noqa: E402
import xsh_prepared  # noqa: E402

MIRROR = "https://mirror.17166969.xyz/current"
MAC_SHIM = '''
_MAC = os.environ.get("SYNC_TEST_MAC_VERSION")
if _MAC is not None:
    platform.mac_ver = lambda *args, **kwargs: (_MAC, ("", "", ""), "arm64")
'''
STAGES = re.compile(r"(\.(?:agent-desktop-activate|ghostty-custom-previous|ghostty-custom|agent-desktop))\.[A-Za-z0-9_]{4,}|\.settings\.json\.\d+")
FILE_NAMES = {"antigravity-install": "ANTIGRAVITY_SCRIPT", "muse-install": "MUSE_SCRIPT"}
DESKTOP = "https://api.github.com/repos/vercel-labs/agent-desktop/releases/latest"
HOST = os.uname().nodename.split(".")[0]


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


SKIPPED = (".local/share/buildlib/cache",)
SET_GROUP_ID = "XshAppToolsTests.test_fx_folder_keeps_the_set_group_id_bit_its_home_passes_down_like_python.json"


def mode(entry: str) -> int:
    return int(entry.split(" ", 2)[1], 8)


def content(entry: str) -> str:
    return entry.split(" ", 2)[2].removeprefix("text:")


def tar_gz(members: dict[str, bytes], *, mode: int = 0o644) -> bytes:
    """A reproducible tar.gz of regular files and the `link:NAME=TARGET` and `hardlink:NAME=TARGET` keys."""
    buffer = io.BytesIO()
    with gzip.GzipFile(fileobj=buffer, mode="wb", mtime=0) as compressed, tarfile.open(fileobj=compressed, mode="w") as bundle:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size, info.mode = len(data), mode
            if name.startswith(("link:", "hardlink:")):
                kind, spec = name.split(":", 1)
                info.name, info.linkname = spec.split("=", 1)
                info.type, info.size = (tarfile.SYMTYPE if kind == "link" else tarfile.LNKTYPE), 0
            bundle.addfile(info, io.BytesIO(data) if info.size else None)
    return buffer.getvalue()


class XshAppToolsTests(release.XshReleaseToolsTests):
    """`sync tools` for the application tools over served mirrors and releases, checked against the fixtures in
    `tools/sync/fixtures/test_xsh_tools_harness_b` (recorded with `sh tools/sync/fixtures/record test_xsh_tools_harness_b`)."""

    maxDiff = None

    @override
    def setUp(self) -> None:
        super().setUp()
        shutil.copy2(SOURCE / "fx-settings.json", self.root / "tools/sync")
        shim = self.root / "shim/sitecustomize.py"
        shim.write_text(shim.read_text() + MAC_SHIM)
        self.flags = self.root / "flags"
        self.flags.mkdir()
        self.fx_tag = "v1"
        self.setenv("SYNC_TEST_MAC_VERSION", "27.2.1")
        self.setenv("PYTHONDONTWRITEBYTECODE", "1")
        self._script("bin/sw_vers", "#!/bin/sh\nprintf '%s\\n' \"$SYNC_TEST_MAC_VERSION\"\n")
        self.setenv("SYNC_TEST_LOG", str(self.commands))
        self.fixture = xsh_prepared.Fixture(self, self.root)

    def flag(self, name: str):
        (self.flags / name).write_text("")

    def pin(self, artifact: str, pinned: str):
        """Point the executor's copy of the sources at a mirror digest."""
        if self.fixture.executor == "python":
            installer = self.root / "tools/sync/installer.py"
            installer.write_text(re.sub(rf'("{artifact}": ")[0-9a-f]{{64}}(")', rf"\g<1>{pinned}\g<2>", installer.read_text()))
        module = self.root / "tools/sync/sync_app_tools.xsh"
        module.write_text(re.sub(rf'(const {FILE_NAMES[artifact]} = ")[0-9a-f]{{64}}(")', rf"\g<1>{pinned}\g<2>", module.read_text()))

    def mirror(self, artifact: str, script: str = "", *, members: dict[str, bytes] | None = None, pinned: str = "", **extra: object):
        """Serve a mirror archive holding `script` as install.sh and pin its digest."""
        body = release.tar_xz(members if members is not None else {"install.sh": script.encode()})
        self.put(f"{MIRROR}/{artifact}.tar.xz", body, **extra)
        self.pin(artifact, pinned or digest(body))

    def log(self) -> str:
        return f"'{self.commands}'"

    def home_check(self) -> str:
        return f"\"$([ \"$HOME\" = '{self.root}/home' ] && echo real || echo private)\""

    def antigravity_script(self) -> str:
        return f"""#!/bin/sh
[ ! -f '{self.flags}/installer-fails' ] || exit 3
printf 'agy-install home=%s args=%s\\n' {self.home_check()} "$*" >> {self.log()}
[ ! -f '{self.flags}/installer-skips' ] || exit 0
mkdir -p "$2"
cat > "$2/agy" <<'AGY'
#!/bin/sh
printf 'agy %s\\n' "$*" >> {self.log()}
[ ! -f '{self.flags}/setup-fails' ] || exit 4
AGY
chmod 755 "$2/agy"
"""

    def muse_script(self) -> str:
        return f"""#!/bin/sh
[ ! -f '{self.flags}/installer-fails' ] || exit 3
printf 'muse-install dir=%s modify=%s home=%s\\n' "$MUSE_INSTALL_DIR" "$MUSE_NO_MODIFY_PATH" {self.home_check()} >> {self.log()}
[ ! -f '{self.flags}/installer-skips' ] || exit 0
mkdir -p "$MUSE_INSTALL_DIR"
printf '#!/bin/sh\\necho muse\\n' > "$MUSE_INSTALL_DIR/muse"
chmod 755 "$MUSE_INSTALL_DIR/muse"
"""

    def normalize(self, text: str) -> str:
        return STAGES.sub(lambda found: ".settings.json.<pid>" if "settings" in found.group(0) else found.group(1) + ".<stage>", super().normalize(text))

    def snapshot_home(self) -> dict[str, str]:
        return {self.normalize(name): self.normalize(entry.replace(xsh_prepared.ROOT_TOKEN, str(self.root)))
                for name, entry in xsh_prepared.tree(self.root / "home", self.root, SKIPPED).items()}

    @override
    def observe(self, result: subprocess.CompletedProcess[str]) -> dict[str, Any]:
        commands = self.commands.read_text().splitlines() if self.commands.exists() else []
        self.commands.unlink(missing_ok=True)
        lines = result.stdout.splitlines()
        report = json.loads(self.normalize(lines[-1]))
        if report["host"] == HOST:
            report["host"] = "<host>"
        return {"stdout": [self.normalize(line) for line in lines[:-1]],
                "stderr": [self.normalize(line) for line in result.stderr.splitlines() if not line.startswith("sh: ")],
                "report": report, "home": self.snapshot_home(), "commands": [self.normalize(line) for line in commands]}

    def owned(self, home: dict[str, str]) -> list[str]:
        return content(home[".local/state/sync/dl-owned"]).splitlines()

    def trace(self, executor: str, tools: list[str], steps) -> list[dict[str, Any]]:
        for flag in self.flags.iterdir():
            flag.unlink()
        return super().trace(executor, tools, steps)

    def compare(self, tools: list[str], steps) -> list[dict[str, Any]]:
        """Run the steps on a fresh home and check each observation against the recorded one."""
        observed = self.trace(self.fixture.executor, tools, steps)
        for observation in observed:
            self.fixture.check(observation)
        return observed

    def test_antigravity_installs_keeps_and_refuses_like_python(self):
        def fresh():
            self.mirror("antigravity-install", self.antigravity_script())

        steps = self.compare(["agy"], [(fresh, 0), (fresh, 0)])
        self.assertEqual(self.states(steps[0]), ["applied"])
        self.assertEqual(steps[0]["stdout"][:2], ["↓ Installing Antigravity CLI ..."] + steps[0]["stdout"][1:2])
        self.assertIn(f"✓ Installed Antigravity CLI ({self.root}/home/.local/bin/agy)", steps[0]["stdout"])
        self.assertEqual(steps[0]["commands"], [f"agy-install home=private args=--dir {self.root}/home/.local/bin",
                                                "agy install --dir " + f"{self.root}/home/.local/bin --skip-aliases --skip-path"])
        self.assertEqual(steps[1]["stdout"], ["· agy is installed"])
        self.assertEqual(steps[1]["commands"], [])
        self.assertEqual(steps[1]["home"], steps[0]["home"])
        self.assertIn(f"F\t{self.root}/home/.local/bin/agy", self.owned(steps[0]["home"]))
        self.assertEqual(mode(steps[0]["home"][".local/bin/agy"]), 0o755)
        alias = self.compare(["antigravity"], [(fresh, 0)])
        self.assertEqual(alias[0]["home"], steps[0]["home"])

    def test_antigravity_refusals_match_python(self):
        good = self.antigravity_script()
        url = f"{MIRROR}/antigravity-install.tar.xz"
        cases = {
            "unavailable": (lambda: self.refuse(url, 404), "the mirror installer is unavailable"),
            "absent": (lambda: None, "the mirror installer is unavailable"),
            "checksum": (lambda: self.mirror("antigravity-install", good, pinned="0" * 64), "the mirror installer checksum mismatch"),
            "member": (lambda: self.mirror("antigravity-install", members={"other.sh": b"x"}), "the mirror installer archive is missing install.sh"),
            "installer": (lambda: (self.mirror("antigravity-install", good), self.flag("installer-fails")), "official installer failed"),
            "silent": (lambda: (self.mirror("antigravity-install", good), self.flag("installer-skips")),
                       f"official installer did not install {self.root}/home/.local/bin/agy"),
            "setup": (lambda: (self.mirror("antigravity-install", good), self.flag("setup-fails")), "official setup failed"),
        }
        for name, (prepare, fragment) in cases.items():
            result = self.compare(["agy"], [(prepare, 1)])
            self.expect_failure(result[0], fragment)
            self.assertNotIn(".local/state/dl/agy", result[0]["home"], name)
        self.assertEqual(self.compare(["agy"], [(lambda: (self.mirror("antigravity-install", good), self.flag("setup-fails")), 1)])[0]["home"][".local/bin/agy"].split(" ")[0], "file")

    def missing_bash(self):
        tools = self.root / "minimal-bin"
        tools.mkdir()
        for name in ("sh", "dirname", "cat", "mkdir", "mv", "rm", "ls", "env", "cksum", "printf", "uname", "date", "sleep", "tr", "head", "sed", "chmod"):
            for directory in ("/bin", "/usr/bin"):
                if (Path(directory) / name).exists() and not (tools / name).exists():
                    (tools / name).symlink_to(Path(directory) / name)
        (tools / "uname").unlink()
        (tools / "uname").symlink_to(self.root / "bin/uname")
        self.setenv("PATH", str(tools))
        return self.compare(["agy"], [(lambda: self.mirror("antigravity-install", self.antigravity_script()), 1)])

    def test_a_missing_bash_fails_like_python(self):
        result = self.missing_bash()
        self.expect_failure(result[0], "FileNotFoundError: [Errno 2] No such file or directory: 'bash'")

    @unittest.skipIf(xsh_prepared.recording(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        name = "XshAppToolsTests.test_a_missing_bash_fails_like_python.json"
        recorded = json.loads((xsh_prepared.FIXTURES / self.fixture.module / name).read_text())[0]
        directory = self.root / "corrupted"
        directory.mkdir()

        recorded["home"]["extra"] = "unexpected entry"
        (directory / self.fixture.path.name).write_text(json.dumps([recorded]))
        self.fixture = xsh_prepared.Fixture(self, self.root, directory)
        with self.assertRaisesRegex(self.failureException, "observation 1 of"):
            self.missing_bash()

    def test_muse_installs_keeps_and_replaces_a_legacy_binary_like_python(self):
        self._script("bin/file", "#!/bin/sh\ncase \"$(head -c 5 \"$2\")\" in MACHO) echo 'Mach-O 64-bit executable arm64' ;; ELFEL) echo 'ELF 64-bit LSB executable' ;; "
                                 "*) echo 'POSIX shell script text executable' ;; esac\n")
        launcher = self.root / "home/.local/bin/muse"
        state = self.root / "home/.local/state/dl/muse"

        def fresh():
            self.mirror("muse-install", self.muse_script())

        def legacy():
            launcher.write_bytes(b"MACHO legacy")
            launcher.chmod(0o755)
            state.write_text("old-record\n")

        def elf():
            launcher.write_bytes(b"ELFEL legacy")
            launcher.chmod(0o755)
            state.write_text("old-record\n")

        def script():
            launcher.write_text("#!/bin/sh\necho kept\n")
            launcher.chmod(0o755)
            state.write_text("old-record\n")

        steps = self.compare(["muse"], [(fresh, 0), (fresh, 0), (legacy, 0), (elf, 0), (script, 0)])
        self.assertEqual(self.states(steps[0]), ["applied"] * 1)
        self.assertEqual(steps[0]["commands"], [f"muse-install dir={self.root}/home/.local/bin modify=1 home=real"])
        self.assertIn(f"✓ Installed Muse Code launcher ({self.root}/home/.local/bin/muse)", steps[0]["stdout"])
        self.assertEqual(steps[1]["stdout"], ["· muse is installed"])
        self.assertEqual(steps[2]["commands"], steps[0]["commands"])
        self.assertNotIn(".local/state/dl/muse", steps[2]["home"])
        self.assertEqual(steps[3]["commands"], steps[0]["commands"])
        self.assertNotIn(".local/state/dl/muse", steps[3]["home"])
        self.assertEqual(steps[4]["commands"], [])
        self.assertTrue(steps[4]["home"][".local/state/dl/muse"].startswith("file "))
        self.assertEqual(content(steps[4]["home"][".local/bin/muse"]), "#!/bin/sh\necho kept\n")

    def test_muse_without_the_file_tool_keeps_a_recorded_launcher_with_a_warning(self):
        tools = self.root / "minimal-bin"
        tools.mkdir()
        for name in ("sh", "dirname", "cat", "mkdir", "mv", "rm", "ls", "env", "cksum", "printf", "uname", "date", "sleep", "tr", "head", "sed", "chmod"):
            for directory in ("/bin", "/usr/bin"):
                if (Path(directory) / name).exists() and not (tools / name).exists():
                    (tools / name).symlink_to(Path(directory) / name)
        (tools / "uname").unlink()
        (tools / "uname").symlink_to(self.root / "bin/uname")
        self.setenv("PATH", str(tools))

        def recorded():
            launcher = self.root / "home/.local/bin/muse"
            launcher.parent.mkdir(parents=True, exist_ok=True)
            launcher.write_text("#!/bin/sh\n")
            launcher.chmod(0o755)
            state = self.root / "home/.local/state/dl/muse"
            state.parent.mkdir(parents=True, exist_ok=True)
            state.write_text("old\n")

        result = self.compare(["muse"], [(recorded, 0)])
        self.assertIn("! Warning: file is required to identify the existing Muse launcher; keeping it", result[0]["stderr"])
        self.assertEqual(result[0]["stdout"], ["· muse is installed"])

    def test_muse_refusals_match_python(self):
        for name, prepare, fragment in (
            ("unavailable", lambda: None, "the mirror installer is unavailable"),
            ("installer", lambda: (self.mirror("muse-install", self.muse_script()), self.flag("installer-fails")), "official installer failed"),
            ("silent", lambda: (self.mirror("muse-install", self.muse_script()), self.flag("installer-skips")),
             f"official installer did not install {self.root}/home/.local/bin/muse"),
            ("checksum", lambda: self.mirror("muse-install", self.muse_script(), pinned="1" * 64), "the mirror installer checksum mismatch"),
        ):
            result = self.compare(["muse"], [(prepare, 1)])
            self.expect_failure(result[0], fragment)
            self.assertNotIn(".local/bin/muse", result[0]["home"], name)

    def fx_release(self, tag: str = "", *, sums: str = "ok", members: dict[str, bytes] | None = None, body: bytes | None = None,
                   feed: bool = True, **extra: object) -> str:
        """Serve fx's feed, archive and checksum; returns the asset name."""
        tag = tag or self.fx_tag
        asset = f"fx-{'macos-aarch64' if self.platform == 'darwin' else 'linux-x86_64'}.tar.gz"
        base = f"https://github.com/vercel-labs/fx/releases/download/{tag}"
        if feed:
            self.feed("vercel-labs/fx", [(tag, "2026-01-02T00:00:00Z")])
        packed = body if body is not None else tar_gz({"fx": release.program("fx", tag)} if members is None else members)
        self.put(f"{base}/{asset}", packed, **extra)
        self.fixtures.pop(f"{base}/{asset}.sha256", None)
        self.publish()
        if sums == "ok":
            self.put(f"{base}/{asset}.sha256", f"{digest(packed)}  {asset}\n".encode())
        elif sums == "bare":
            self.put(f"{base}/{asset}.sha256", f"{digest(packed)}".encode())
        elif sums == "short":
            self.put(f"{base}/{asset}.sha256", b"abc  x\n")
        elif sums == "nonhex":
            self.put(f"{base}/{asset}.sha256", ("z" * 64 + "  x\n").encode())
        elif sums == "empty":
            self.put(f"{base}/{asset}.sha256", b"\n")
        elif sums == "upper":
            self.put(f"{base}/{asset}.sha256", f"{digest(packed).upper()}  {asset}\n".encode())
        elif sums == "wrong":
            self.put(f"{base}/{asset}.sha256", f"{'1' * 64}  {asset}\n".encode())
        return asset

    def settings(self) -> Path:
        return self.root / "home/.fx/settings.json"

    def test_fx_installs_repeats_and_merges_its_settings_like_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.fx_installs_and_merges_on(platform)

    def fx_installs_and_merges_on(self, platform: str):
        self.use(platform)
        tracked = json.loads((SOURCE / "fx-settings.json").read_text())

        def edited():
            self.settings().write_text(json.dumps({"provider": "other", "models": {"gateway": "mine", "extra": "kept"}, "custom": {"deep": [1, 2.5, "é"]},
                                                   "auto_upgrade": True}))

        steps = self.compare(["fx"], [(self.fx_release, 0), (self.fx_release, 0), (lambda: self.fx_release("v2"), 0), (edited, 0), (lambda: None, 0)])
        self.assertEqual(self.states(steps[0]), ["applied"], platform)
        self.assertEqual(steps[0]["stdout"][0], f"↓ Downloading fx v1 ({'macos-aarch64' if platform == 'darwin' else 'linux-x86_64'}) ...")
        self.assertIn(f"✓ Wrote {self.settings()}", steps[0]["stdout"])
        home = steps[0]["home"]
        self.assertEqual(home[".fx"], "dir 700")
        self.assertEqual(mode(home[".fx/settings.json"]), 0o600)
        self.assertEqual(mode(home[".local/bin/fx"]), 0o711)
        self.assertTrue(home[".local/state/dl/fx"].startswith("file "))
        self.assertIn(f"F\t{self.root}/home/.local/bin/fx", self.owned(home))
        self.assertEqual(steps[1]["stdout"], ["· fx is current (v1)"])
        self.assertEqual(steps[1]["home"], steps[0]["home"])
        self.assertEqual(steps[2]["stdout"][-1], f"✓ Installed {self.root}/home/.local/bin/fx (v2)")
        self.assertNotIn("Wrote", "\n".join(steps[2]["stdout"]))
        self.assertEqual(steps[3]["stdout"], ["· fx is current (v2)", f"✓ Wrote {self.settings()}"])
        self.assertEqual(steps[4]["stdout"], ["· fx is current (v2)"])
        self.assertEqual(steps[4]["home"], steps[3]["home"])
        merged = steps[3]["home"][".fx/settings.json"]
        self.assertEqual(mode(merged), 0o600)
        self.assertEqual(content(merged), self.expected_settings(tracked), platform)
        self.assertEqual(platform == "darwin", steps[0]["commands"] != [])

    @staticmethod
    def expected_settings(tracked: dict[str, Any]) -> str:
        current: dict[str, object] = {"provider": "other", "models": {"gateway": "mine", "extra": "kept"}, "custom": {"deep": [1, 2.5, "é"]}, "auto_upgrade": True}
        merged = dict(current)
        for key, value in tracked.items():
            existing = current.get(key)
            merged[key] = {**existing, **value} if isinstance(value, dict) and isinstance(existing, dict) else value
        return json.dumps(merged, indent=2) + "\n"

    @unittest.skipIf(not xsh_prepared.recording() and not (xsh_prepared.FIXTURES / "test_xsh_tools_harness_b" / SET_GROUP_ID).is_file(),
                     "no Linux recording of Python's fx install: run sh tools/sync/fixtures/record test_xsh_tools_harness_b on Linux, where a set-group-ID home passes the bit down")
    def test_fx_folder_keeps_the_set_group_id_bit_its_home_passes_down_like_python(self):
        """Alpine's adduser creates homes 2755, and Python's mkdir(mode=0o700) keeps the bit Linux gives ~/.fx."""
        self.use("linux")
        home = self.root / "home"
        self.reset_home()
        home.chmod(0o2755)
        (home / "probe").mkdir()
        made = stat.S_IMODE((home / "probe").stat().st_mode)
        if not made & stat.S_ISGID:
            self.skipTest("this filesystem does not pass a set-group-ID bit to new directories (macOS)")

        def setgid_home():
            home.chmod(0o2755)
            self.fx_release()

        self.trace(self.fixture.executor, ["fx"], [(setgid_home, 0)])
        folder = oct(stat.S_IMODE((home / ".fx").stat().st_mode))
        self.fixture.check(folder)
        self.assertEqual(folder, oct(0o2700))

    def test_fx_settings_edge_cases_match_python(self):
        self.use("linux")
        folder = self.root / "home/.fx"
        tracked = json.loads((SOURCE / "fx-settings.json").read_text())

        def with_settings(text: str | None = None, *, link: bool = False, mode: int | None = None):
            def prepare():
                self.fx_release()
                folder.mkdir(parents=True, exist_ok=True)
                if mode is not None:
                    folder.chmod(mode)
                if link:
                    (self.root / "elsewhere.json").write_text('{"kept": true}')
                    self.settings().symlink_to(self.root / "elsewhere.json")
                elif text is not None:
                    self.settings().write_text(text)
            return prepare

        for name, text in {
            "invalid": "{not json", "blank": "  ", "empty": "", "compact": json.dumps(tracked, separators=(",", ":")),
            "same-values": json.dumps({"models": dict(tracked["models"]), **{key: value for key, value in tracked.items() if key != "models"}}),
            "unicode": '{"zz": "é\\ud83d\\ude00", "n": 1.50, "big": 123456789012345678901234567890, "e": 1E5, "nested": {"a": []}, "t": {}}',
            "duplicate": '{"provider": "a", "x": 1, "provider": "b"}',
            "object-models-string": '{"models": "text"}', "string-provider-object": '{"provider": {"a": 1}}',
        }.items():
            with self.subTest(case=name):
                result = self.compare(["fx"], [(with_settings(text), 0)])
                if name == "invalid":
                    self.assertIn(f"! Warning: {self.settings()} is not valid JSON; fx settings left unchanged", result[0]["stderr"])
        for name, text in {"list": "[1]", "null": "null", "number": "7"}.items():
            with self.subTest(case=name):
                result = self.trace(self.fixture.executor, ["fx"], [(with_settings(text), 1)])[0]
                self.fixture.check({**result, "report": None})
                self.assertEqual(self.states(result), ["failed"])
                self.assertEqual(self.settings().read_text(), text)
        result = self.compare(["fx"], [(with_settings(link=True), 0)])
        self.assertTrue(result[0]["home"][".fx/settings.json"].startswith("file "))
        self.assertEqual((self.root / "elsewhere.json").read_text(), '{"kept": true}')
        result = self.compare(["fx"], [(with_settings(mode=0o755), 0)])
        self.assertEqual(mode(result[0]["home"][".fx/settings.json"]), 0o600)

    def test_fx_settings_failures_match_python(self):
        self.use("linux")

        def file_in_the_way():
            self.fx_release()
            (self.root / "home").mkdir(exist_ok=True)
            (self.root / "home/.fx").write_text("not a folder")

        result = self.compare(["fx"], [(file_in_the_way, 1)])
        self.expect_failure(result[0], "FileExistsError: [Errno 17] File exists: ")
        self.assertTrue(result[0]["home"][".local/bin/fx"].startswith("file "))

        def directory_in_the_way():
            self.fx_release()
            self.settings().mkdir(parents=True)

        result = self.compare(["fx"], [(directory_in_the_way, 1)])
        self.expect_failure(result[0], "IsADirectoryError: [Errno 21] Is a directory: ")
        self.assertIn(".fx/.settings.json.<pid>", result[0]["home"])

    def test_fx_binary_refusals_and_kept_installs_match_python(self):
        for platform in ("darwin", "linux"):
            with self.subTest(platform=platform):
                self.fx_refusals_on(platform)

    def fx_refusals_on(self, platform: str):
        self.use(platform)
        asset = f"fx-{'macos-aarch64' if platform == 'darwin' else 'linux-x86_64'}.tar.gz"
        cases: dict[str, tuple[Callable[[], Any], str, bool]] = {
            "no release": (lambda: self.unserve("https://github.com/vercel-labs/fx/releases.atom"), "no release found", True),
            "no checksum": (lambda: self.fx_release(sums="none"), f"{asset}.sha256 is unavailable", True),
            "short checksum": (lambda: self.fx_release(sums="short"), f"{asset}.sha256 is invalid", True),
            "non-hex checksum": (lambda: self.fx_release(sums="nonhex"), f"{asset}.sha256 is invalid", True),
            "empty checksum": (lambda: self.fx_release(sums="empty"), f"{asset}.sha256 is invalid", True),
            "wrong checksum": (lambda: self.fx_release(sums="wrong"), f"{asset} checksum mismatch", False),
            "upper checksum": (lambda: self.fx_release(sums="upper"), f"{asset} checksum mismatch", False),
            "download": (lambda: self.fx_release(status_unranged=500), f"{asset} download failed", False),
            "no member": (lambda: self.fx_release(members={"other": b"x"}), f"{asset} does not contain exactly one fx binary", False),
            "two members": (lambda: self.fx_release(members={"fx": b"one", "link:fx=other": b""}), "does not contain exactly one fx binary", False),
            "not an archive": (lambda: self.fx_release(body=b"plain"), f"{asset} does not contain exactly one fx binary", False),
            "empty member": (lambda: self.fx_release(members={"fx": b""}), f"{asset} could not extract fx", False),
        }
        for name, (damage, fragment, kept) in cases.items():
            def broken(damage=damage):
                self.fx_release()
                damage()

            refused = self.compare(["fx"], [(broken, 1)])
            self.expect_failure(refused[0], fragment)
            self.assertNotIn(".local/bin/fx", refused[0]["home"], (platform, name))
            self.assertNotIn(".fx/settings.json", refused[0]["home"], (platform, name))
            def upgraded(broken=broken):
                self.fx_tag = "v2"
                broken()
                self.fx_tag = "v1"

            result = self.compare(["fx"], [(self.fx_release, 0), (upgraded, 0 if kept else 1)])
            if kept:
                self.assertIn("! Warning: keeping installed fx (", "\n".join(result[1]["stderr"]), (platform, name))
            else:
                self.expect_failure(result[1], fragment)
            self.assertEqual(result[1]["home"][".local/bin/fx"], result[0]["home"][".local/bin/fx"], (platform, name))

    def test_fx_ownership_and_signing_failures_match_python(self):
        self.use("darwin")

        def signing_fails():
            self.fx_release()
            self.signing.write_text("9")

        result = self.compare(["fx"], [(signing_fails, 1)])
        self.expect_failure(result[0], "fx-macos-aarch64.tar.gz signature verification failed")
        self.assertNotIn(".local/bin/fx", result[0]["home"])
        self.assertFalse([name for name in result[0]["home"] if name.startswith(".local/bin/.fx")])
        self.use("linux")
        elsewhere = self.root / "elsewhere"

        def foreign():
            self.fx_release()
            bin_dir = self.root / "home/.local/bin"
            bin_dir.mkdir(parents=True)
            (bin_dir / "fx").write_text("user's fx")
            (bin_dir / "fx").chmod(0o755)

        def linked():
            self.fx_release()
            elsewhere.write_text("#!/bin/sh\n")
            elsewhere.chmod(0o755)
            bin_dir = self.root / "home/.local/bin"
            bin_dir.mkdir(parents=True)
            (bin_dir / "fx").symlink_to(elsewhere)
            state = self.root / "home/.local/state/dl/fx"
            state.parent.mkdir(parents=True)
            state.write_text("old\n")

        def directory():
            self.fx_release()
            (self.root / "home/.local/bin/fx").mkdir(parents=True)
            state = self.root / "home/.local/state/dl/fx"
            state.parent.mkdir(parents=True)
            state.write_text("old\n")

        for prepare in (foreign, linked, directory):
            result = self.compare(["fx"], [(prepare, 1)])
            self.expect_failure(result[0], f"{self.root}/home/.local/bin/fx already exists outside dl management")
            self.assertNotIn(".local/state/sync/dl-owned", [name for name in result[0]["home"] if "fx" in name and "dl-owned" in name])

    GHOSTTY_BASE = "https://github.com/joshuarli/ghostty/releases/download"
    GHOSTTY_ASSET = "Ghostty-Custom-aarch64-apple-darwin.dmg"
    BUNDLE_ID = "com.joshuarli.ghostty-custom"

    def ghostty_setup(self):
        self.use("darwin")
        self.setenv("GHOSTTY_APPLICATIONS_DIR", str(self.root / "home/Applications"))
        log = self.log()
        flags = self.flags
        self._script("bin/hdiutil", f"""#!/bin/sh
printf 'hdiutil %s\\n' "$1" >> {log}
[ "$1" = attach ] || exit 0
mnt="$4"; image="$5"
grep -q '^invalid' "$image" && exit 1
app="$mnt/Ghostty Custom.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
sed -n 's/^bundle=//p' "$image" > "$app/Contents/Info.plist"
sed -n 's/^payload=//p' "$image" > "$app/Contents/Resources/payload"
if grep -q '^exec=yes' "$image"; then
  printf '#!/bin/sh\\n# %s\\n' "$(sed -n 's/^payload=//p' "$image")" > "$app/Contents/MacOS/ghostty"
  chmod 755 "$app/Contents/MacOS/ghostty"
fi
""")
        self._script("bin/ditto", f"#!/bin/sh\nprintf 'ditto\\n' >> {log}\n[ ! -f '{flags}/ditto-fails' ] || exit 5\ncp -R \"$1\" \"$2\"\n")
        self._script("bin/plutil", f"#!/bin/sh\nprintf 'plutil %s\\n' \"$2\" >> {log}\n[ ! -f '{flags}/plutil-fails' ] || exit 1\ncat \"$6\"\n")

    def ghostty_release(self, tag: str = "release-1", *, etag: str = '"one"', bundle: str = BUNDLE_ID, executable: bool = True, payload: str = "v1",
                        body: bytes | None = None, sums: str = "ok", feed: bool = True, **extra: object):
        """Serve Ghostty Custom's feed, disk image and SHA256SUMS."""
        base = f"{self.GHOSTTY_BASE}/{tag}"
        if feed:
            self.feed("joshuarli/ghostty", [(tag, "2026-01-02T00:00:00Z")])
        image = body if body is not None else f"bundle={bundle}\nexec={'yes' if executable else 'no'}\npayload={payload}\n".encode()
        self.put(f"{base}/{self.GHOSTTY_ASSET}", image, etag=etag, **extra)
        self.fixtures.pop(f"{base}/SHA256SUMS", None)
        self.publish()
        if sums == "ok":
            self.sums(base, {self.GHOSTTY_ASSET: digest(image)})
        elif sums == "wrong":
            self.sums(base, {self.GHOSTTY_ASSET: "1" * 64})
        elif sums == "unlisted":
            self.sums(base, {"other.dmg": digest(image)})

    def test_ghostty_custom_installs_repeats_and_replaces_like_python(self):
        self.ghostty_setup()
        launcher = self.root / "home/.local/bin/ghostty-custom"

        def unlinked():
            launcher.unlink()

        def relaunch():
            self.ghostty_release("release-2", etag='"two"', payload="v2")

        def unexecutable():
            (self.root / "home/Applications/Ghostty Custom.app/Contents/MacOS/ghostty").chmod(0o644)

        steps = self.compare(["ghostty"], [(self.ghostty_release, 0), (self.ghostty_release, 0), (relaunch, 0), (unlinked, 0), (lambda: None, 0),
                                           (unexecutable, 0)])
        apps = f"{self.root}/home/Applications"
        self.assertEqual(self.states(steps[0]), ["applied"])
        self.assertEqual(steps[0]["stdout"], [f"↓ Downloading {self.GHOSTTY_ASSET} (release-1) ...", f"✓ Installed {apps}/Ghostty Custom.app (release-1)"])
        self.assertEqual(steps[0]["commands"], ["hdiutil attach", "ditto", "hdiutil detach", "plutil CFBundleIdentifier"])
        home = steps[0]["home"]
        self.assertEqual(home[".local/bin/ghostty-custom"], f"link {apps}/Ghostty Custom.app/Contents/MacOS/ghostty")
        self.assertEqual(content(home[".local/state/dl/ghostty-custom"]), '"one"\n')
        self.assertTrue(home["Applications/Ghostty Custom.app/Contents/Resources/payload"].startswith("file "))
        self.assertIn(f"E\t{apps}", self.owned(home))
        self.assertIn(f"D\t{apps}/Ghostty Custom.app", self.owned(home))
        self.assertEqual(steps[1]["stdout"], ["· ghostty-custom is current (release-1)"])
        self.assertEqual(steps[1]["commands"], [])
        self.assertEqual(steps[1]["home"], home)
        self.assertEqual(content(steps[2]["home"]["Applications/Ghostty Custom.app/Contents/Resources/payload"]), "v2\n")
        self.assertEqual([name for name in steps[2]["home"] if name.startswith("Applications/.")], [])
        self.assertIn("✓ Installed", steps[3]["stdout"][-1])
        self.assertEqual(steps[3]["home"][".local/bin/ghostty-custom"], home[".local/bin/ghostty-custom"])
        self.assertEqual(steps[4]["stdout"], ["· ghostty-custom is current (release-2)"])
        self.assertEqual(steps[5]["stdout"][-1], f"✓ Installed {apps}/Ghostty Custom.app (release-2)")
        self.assertEqual(mode(steps[5]["home"]["Applications/Ghostty Custom.app/Contents/MacOS/ghostty"]), 0o755)

    def test_ghostty_custom_refusals_match_python(self):
        self.ghostty_setup()
        asset = self.GHOSTTY_ASSET
        url = f"{self.GHOSTTY_BASE}/release-1/{asset}"
        cases: dict[str, tuple[Callable[[], Any], str, bool]] = {
            "no prerelease": (lambda: self.unserve("https://github.com/joshuarli/ghostty/releases.atom"), "no prerelease found", True),
            "no asset": (lambda: self.refuse(url, 404), f"{asset} is not available in release-1", True),
            "download": (lambda: self.ghostty_release(etag='"two"', status_unranged=500), "download failed", False),
            "no sums": (lambda: self.ghostty_release(etag='"two"', sums="none"), "SHA256SUMS download failed", False),
            "unlisted": (lambda: self.ghostty_release(etag='"two"', sums="unlisted"), "checksum mismatch", False),
            "mismatch": (lambda: self.ghostty_release(etag='"two"', sums="wrong"), "checksum mismatch", False),
            "bad image": (lambda: self.ghostty_release(etag='"two"', body=b"invalid image"), "release image is invalid", False),
            "ditto": (lambda: (self.ghostty_release(etag='"two"'), self.flag("ditto-fails")), "release archive is invalid", False),
            "no executable": (lambda: self.ghostty_release(etag='"two"', executable=False), "release archive is invalid", False),
            "bundle": (lambda: self.ghostty_release(etag='"two"', bundle="com.example.other"),
                       f"bundle id com.example.other does not match {self.BUNDLE_ID}", False),
            "plutil": (lambda: (self.ghostty_release(etag='"two"'), self.flag("plutil-fails")),
                       f"bundle id unknown does not match {self.BUNDLE_ID}", False),
        }
        for name, (damage, fragment, unchecked) in cases.items():
            def broken(damage=damage):
                self.ghostty_release()
                damage()

            refused = self.compare(["ghostty"], [(broken, 1)])
            self.expect_failure(refused[0], fragment)
            self.assertNotIn(".local/bin/ghostty-custom", refused[0]["home"], name)
            self.assertNotIn("Applications/Ghostty Custom.app", refused[0]["home"], name)
            result = self.compare(["ghostty"], [(self.ghostty_release, 0), (broken, 0 if unchecked else 1)])
            if unchecked:
                self.assertIn("! Warning: keeping installed ghostty-custom (", "\n".join(result[1]["stderr"]), name)
            else:
                self.expect_failure(result[1], fragment)
            self.assertEqual(result[1]["home"]["Applications/Ghostty Custom.app/Contents/Resources/payload"],
                             result[0]["home"]["Applications/Ghostty Custom.app/Contents/Resources/payload"], name)

    def test_ghostty_custom_unmanaged_application_and_launcher_match_python(self):
        self.ghostty_setup()
        apps = self.root / "home/Applications"
        app = apps / "Ghostty Custom.app"
        launcher = self.root / "home/.local/bin/ghostty-custom"
        elsewhere = self.root / "elsewhere"

        def unmanaged_app():
            self.ghostty_release()
            (app / "Contents").mkdir(parents=True)

        def linked_app():
            self.ghostty_release()
            apps.mkdir(parents=True)
            elsewhere.mkdir(exist_ok=True)
            app.symlink_to(elsewhere)

        def foreign_launcher():
            self.ghostty_release()
            launcher.parent.mkdir(parents=True)
            launcher.write_text("user's launcher")

        def foreign_link():
            self.ghostty_release()
            launcher.parent.mkdir(parents=True)
            launcher.symlink_to(elsewhere)

        for prepare, fragment in ((unmanaged_app, f"existing {app} is not managed by dl"), (linked_app, f"existing {app} is not managed by dl"),
                                  (foreign_launcher, f"existing {launcher} is not managed by dl"), (foreign_link, f"existing {launcher} is not managed by dl")):
            result = self.compare(["ghostty"], [(prepare, 1)])
            self.expect_failure(result[0], fragment)
            self.assertEqual(result[0]["commands"], [])

    def test_ghostty_custom_platform_refusal_and_redirected_skip(self):
        self.ghostty_setup()
        self.use("linux")
        result = self.compare(["ghostty-custom"], [(lambda: None, 1)])
        self.expect_failure(result[0], "macOS only")
        self.use("darwin")
        apps = Path(self.env["GHOSTTY_APPLICATIONS_DIR"])
        self.assertTrue(apps.is_relative_to(self.root))
        self.reset_home()
        self.fixtures.clear()
        self.publish()
        result = self.sync_with(self.fixture.executor, "tools", "ghostty", status=1)
        stdout = result.stdout.replace(f"sync tools  {HOST}\n", "sync tools  <host>\n", 1)
        self.fixture.check({"stdout": stdout, "stderr": [self.normalize(line) for line in result.stderr.splitlines() if not line.startswith(("sh: ", "bash: "))]})
        self.assertIn("Skipping ghostty-custom: no prerelease found", result.stderr)
        self.assertNotIn("does not support", result.stderr)
        self.assertFalse((self.root / "home/.local/state/sync/dl-owned").exists())
        self.assertFalse(apps.exists() and any(apps.iterdir()))

    def desktop_payload(self, version: str = "1.3.1", *, bad_skill: bool = False, target: str = "aarch64", system: str = "macos", skill: str = "",
                        content: str = "") -> bytes:
        responses = {"version": {"ok": True, "data": {"version": version, "target": target, "os": system}}}
        for name, canonical in (("desktop", "agent-desktop"), ("platform", "agent-desktop-macos")):
            responses[f"skills get {name}"] = {"ok": not bad_skill, "data": {"skill": skill or canonical, "content": content or f"---\nname: {canonical}\n---\n"}}
        cases = "\n".join(f"'{command}') printf '%s\\n' '{json.dumps(response)}';;" for command, response in responses.items())
        return f"#!/bin/sh\nprintf 'agent-desktop %s\\n' \"$*\" >> \"$SYNC_TEST_LOG\"\ncase \"$*\" in\n{cases}\n*) exit 2;;\nesac\n".encode()

    def desktop_release(self, version: str = "1.3.1", *, binary_version: str = "", members: dict[str, bytes] | None = None, body: bytes | None = None,
                        listed: str = "", metadata: Any = None, raw: bytes | None = None, algorithm: str = "sha256", **payload: Any) -> str:
        """Serve agent-desktop's latest-release metadata and archive; returns the archive URL."""
        asset = f"agent-desktop-v{version}-aarch64-apple-darwin.tar.gz"
        packed = body if body is not None else tar_gz(members if members is not None else {
            "agent-desktop": self.desktop_payload(binary_version or version, **payload),
            "agent-desktop-macos-helper": b"#!/bin/sh\n# packaged helper\nexit 0\n"})
        document = metadata if metadata is not None else {"tag_name": f"v{version}", "assets": [{"name": asset, "digest": f"{algorithm}:{listed or digest(packed)}"}]}
        self.put(DESKTOP, raw if raw is not None else json.dumps(document).encode())
        url = f"https://github.com/vercel-labs/agent-desktop/releases/download/v{version}/{asset}"
        self.put(url, packed)
        return url

    def test_agent_desktop_installs_repeats_and_upgrades_like_python(self):
        data = self.root / "home/.local/share"
        steps = self.compare(["agent-desktop"], [(self.desktop_release, 0), (self.desktop_release, 0), (lambda: self.desktop_release("1.3.2"), 0),
                                                 (lambda: self.desktop_release("1.3.2"), 0)])
        self.assertEqual(self.states(steps[0]), ["applied"])
        launcher = f"{self.root}/home/.local/bin/agent-desktop"
        self.assertEqual(steps[0]["stdout"][0], "↓ Downloading agent-desktop v1.3.1 (agent-desktop-v1.3.1-aarch64-apple-darwin.tar.gz) ...")
        self.assertEqual(steps[0]["stdout"][-1], "✓ Installed agent-desktop v1.3.1 with macOS helper")
        self.assertEqual(steps[0]["stderr"], ["! Warning: grant Accessibility and Screen Recording to the launching app in System Settings: "
                                             "run agent-desktop permissions --guide"])
        self.assertEqual(steps[0]["commands"], ["agent-desktop version", "agent-desktop skills get desktop", "agent-desktop skills get platform"])
        record = f"v1.3.1:{digest(tar_gz({'agent-desktop': self.desktop_payload(), 'agent-desktop-macos-helper': b'#!/bin/sh\n# packaged helper\nexit 0\n'}))}"
        home = steps[0]["home"]
        release_dir = f"{data}/agent-desktop-native/releases/v1.3.1-{record.split(':')[1][:12]}"
        self.assertEqual(home[".local/bin/agent-desktop"], f"link {data}/agent-desktop-native/current/bin/agent-desktop")
        self.assertEqual(home[".local/share/agent-desktop-native/current"], f"link {release_dir}")
        self.assertEqual(content(home[".local/state/dl/agent-desktop"]), f"{record}\n")
        for name, expected in ((".local/share", 0o755), (".local/share/agent-desktop-native", 0o700), (".local/share/agent-desktop-native/releases", 0o700)):
            self.assertEqual(home[name], f"dir {expected:o}", name)
        owned = self.owned(home)
        for claim in (f"D\t{release_dir}", f"F\t{launcher}", f"F\t{data}/agent-desktop-native/current", f"E\t{data}/agent-desktop-native",
                      f"E\t{data}/agent-desktop-native/releases"):
            self.assertIn(claim, owned)
        self.assertEqual(steps[1]["stdout"], ["· agent-desktop is current (v1.3.1, with macOS helper)"])
        self.assertEqual(steps[1]["stderr"], [])
        self.assertEqual(steps[1]["home"], home)
        self.assertEqual(steps[2]["stdout"][-1], "✓ Installed agent-desktop v1.3.2 with macOS helper")
        self.assertEqual(len([name for name in steps[2]["home"] if re.fullmatch(r"\.local/share/agent-desktop-native/releases/v[\d.]+-\w+", name)]), 2)
        self.assertEqual(steps[3]["stdout"], ["· agent-desktop is current (v1.3.2, with macOS helper)"])

    def test_agent_desktop_release_discovery_refusals_match_python(self):
        good = "agent-desktop-v1.3.1-aarch64-apple-darwin.tar.gz"
        sha = "a" * 64
        cases: dict[str, Any] = {
            "unserved": lambda: (self.fixtures.pop(DESKTOP, None), self.publish()),
            "not json": lambda: self.desktop_release(raw=b"{broken"),
            "list": lambda: self.desktop_release(raw=b"[]"),
            "no tag": lambda: self.desktop_release(metadata={"assets": []}),
            "bare tag": lambda: self.desktop_release(metadata={"tag_name": "1.3.1", "assets": []}),
            "short tag": lambda: self.desktop_release(metadata={"tag_name": "v1.3", "assets": []}),
            "numeric tag": lambda: self.desktop_release(metadata={"tag_name": 131, "assets": []}),
            "no assets": lambda: self.desktop_release(metadata={"tag_name": "v1.3.1"}),
            "assets object": lambda: self.desktop_release(metadata={"tag_name": "v1.3.1", "assets": {"name": good}}),
            "other asset": lambda: self.desktop_release(metadata={"tag_name": "v1.3.1", "assets": [{"name": "other", "digest": f"sha256:{sha}"}]}),
            "unnamed asset first": lambda: self.desktop_release(metadata={"tag_name": "v1.3.1", "assets": [{"digest": "x"}, {"name": good, "digest": f"sha256:{sha}"}]}),
            "scalar asset first": lambda: self.desktop_release(metadata={"tag_name": "v1.3.1", "assets": ["x", {"name": good, "digest": f"sha256:{sha}"}]}),
            "no digest": lambda: self.desktop_release(metadata={"tag_name": "v1.3.1", "assets": [{"name": good}]}),
            "null digest": lambda: self.desktop_release(metadata={"tag_name": "v1.3.1", "assets": [{"name": good, "digest": None}]}),
            "numeric digest": lambda: self.desktop_release(metadata={"tag_name": "v1.3.1", "assets": [{"name": good, "digest": 7}]}),
            "algorithm": lambda: self.desktop_release(algorithm="sha512"),
            "short digest": lambda: self.desktop_release(listed="abc"),
            "upper digest": lambda: self.desktop_release(listed="A" * 64),
            "no colon": lambda: self.desktop_release(metadata={"tag_name": "v1.3.1", "assets": [{"name": good, "digest": sha}]}),
        }
        reason = "no stable macOS release with a usable SHA-256 digest"
        for name, serve in cases.items():
            refused = self.compare(["agent-desktop"], [(serve, 1)])
            self.expect_failure(refused[0], reason)
            self.assertNotIn(".local/share/agent-desktop-native", refused[0]["home"], name)
            kept = self.compare(["agent-desktop"], [(self.desktop_release, 0), (serve, 0)])
            self.assertIn(f"! Warning: keeping installed agent-desktop ({reason}; will retry next run)", kept[1]["stderr"], name)
            self.assertEqual(kept[1]["home"][".local/bin/agent-desktop"], kept[0]["home"][".local/bin/agent-desktop"], name)
        for version in ("1.3.0", "0.9.9", "1.2.9"):
            refused = self.compare(["agent-desktop"], [(lambda version=version: self.desktop_release(version), 1)])
            self.expect_failure(refused[0], f"latest release v{version} is older than the required v1.3.1")
        newer = self.compare(["agent-desktop"], [(lambda: self.desktop_release("1.10.0"), 0), (lambda: self.desktop_release("2.0"), 0)])
        self.assertEqual(self.states(newer[0]), ["applied"])
        self.assertIn(f"! Warning: keeping installed agent-desktop ({reason}; will retry next run)", newer[1]["stderr"])

    def test_agent_desktop_archive_and_bundle_refusals_match_python(self):
        asset = "agent-desktop-v1.3.1-aarch64-apple-darwin.tar.gz"
        helper = b"#!/bin/sh\nexit 0\n"
        cli = self.desktop_payload()
        cases: dict[str, tuple[Callable[[], Any], str]] = {
            "download": (lambda: self.put(self.desktop_release(), tar_gz({}), status_unranged=500), f"{asset} download failed"),
            "checksum": (lambda: self.desktop_release(listed="1" * 64), f"{asset} checksum mismatch"),
            "not an archive": (lambda: self.desktop_release(body=b"plain"), f"{asset} must contain the CLI and a regular macOS helper"),
            "no helper": (lambda: self.desktop_release(members={"agent-desktop": cli}), f"{asset} must contain the CLI and a regular macOS helper"),
            "extra member": (lambda: self.desktop_release(members={"agent-desktop": cli, "agent-desktop-macos-helper": helper, "other": b"x"}),
                             f"{asset} must contain the CLI and a regular macOS helper"),
            "dotted names": (lambda: self.desktop_release(members={"./agent-desktop": cli, "./agent-desktop-macos-helper": helper}),
                             f"{asset} must contain the CLI and a regular macOS helper"),
            "symlinked helper": (lambda: self.desktop_release(members={"agent-desktop": cli, "link:agent-desktop-macos-helper=agent-desktop": b""}),
                                 f"{asset} must contain the CLI and a regular macOS helper"),
            "hardlinked helper": (lambda: self.desktop_release(members={"agent-desktop": cli, "hardlink:agent-desktop-macos-helper=agent-desktop": b""}),
                                  f"{asset} must contain the CLI and a regular macOS helper"),
            "version": (lambda: self.desktop_release(binary_version="1.3.0"), f"{asset} does not report version 1.3.1 for macos/aarch64"),
            "system": (lambda: self.desktop_release(system="linux"), f"{asset} does not report version 1.3.1 for macos/aarch64"),
            "target": (lambda: self.desktop_release(target="x86_64"), f"{asset} does not report version 1.3.1 for macos/aarch64"),
            "broken skill": (lambda: self.desktop_release(bad_skill=True), "v1.3.1 does not load its built-in desktop skill"),
            "wrong skill": (lambda: self.desktop_release(skill="other"), "v1.3.1 does not load its built-in desktop skill"),
            "unnamed skill": (lambda: self.desktop_release(content="no name here"), "v1.3.1 does not load its built-in desktop skill"),
            "silent cli": (lambda: self.desktop_release(members={"agent-desktop": b"#!/bin/sh\nexit 0\n", "agent-desktop-macos-helper": helper}),
                           f"{asset} does not report version 1.3.1 for macos/aarch64"),
        }
        for name, (serve, fragment) in cases.items():
            result = self.compare(["agent-desktop"], [(serve, 1)])
            self.expect_failure(result[0], fragment)
            self.assertNotIn(".local/bin/agent-desktop", result[0]["home"], name)
            self.assertNotIn(".local/share/agent-desktop-native", result[0]["home"], name)
            self.assertEqual([entry for entry in result[0]["home"] if "/." in entry and "agent-desktop" in entry], [], name)

    def test_agent_desktop_existing_installs_and_platforms_match_python(self):
        data = self.root / "home/.local/share/agent-desktop-native"
        launcher = self.root / "home/.local/bin/agent-desktop"
        state = self.root / "home/.local/state/dl/agent-desktop"
        elsewhere = self.root / "elsewhere"

        def seeded(*, record: bool = True):
            self.desktop_release()
            launcher.parent.mkdir(parents=True, exist_ok=True)
            state.parent.mkdir(parents=True, exist_ok=True)
            if record:
                state.write_text("v1.0.0:" + "b" * 64 + "\n")

        def managed_launcher():
            launcher.symlink_to(data / "current/bin/agent-desktop")

        cases = {
            "foreign launcher": (lambda: (seeded(record=False), launcher.write_text("user's tool")), f"{launcher} already exists outside dl management"),
            "launcher without record": (lambda: (seeded(record=False), managed_launcher()), f"{launcher} already exists outside dl management"),
            "launcher elsewhere": (lambda: (seeded(), launcher.symlink_to(elsewhere)), f"{launcher} already exists outside dl management"),
            "state symlink": (lambda: (seeded(record=False), state.symlink_to(elsewhere)), f"{state} is not a regular install record"),
            "state directory": (lambda: (seeded(record=False), state.mkdir()), f"{state} is not a regular install record"),
            "root file": (lambda: (seeded(record=False), data.parent.mkdir(parents=True, exist_ok=True), data.write_text("x")),
                          f"{data} already exists outside dl management"),
            "root without record": (lambda: (seeded(record=False), data.mkdir(parents=True)), f"{data} already exists outside dl management"),
            "root symlink": (lambda: (seeded(), data.parent.mkdir(parents=True, exist_ok=True), data.symlink_to(self.root)), f"{data} already exists outside dl management"),
            "current directory": (lambda: (seeded(), (data / "current").mkdir(parents=True)), f"{data}/current is not a managed link"),
            "releases file": (lambda: (seeded(), data.mkdir(parents=True), (data / "releases").write_text("x")), f"{data}/releases is not a directory"),
            "releases symlink": (lambda: (seeded(), data.mkdir(parents=True), (data / "releases").symlink_to(self.root)), f"{data}/releases is not a directory"),
            "group-writable parent": (lambda: (seeded(), data.parent.mkdir(parents=True, exist_ok=True), data.parent.chmod(0o775)),
                                      f"{data.parent} must be root/user-owned and not group/world-writable (except sticky directories)"),
        }
        for name, (prepare, fragment) in cases.items():
            result = self.compare(["agent-desktop"], [(prepare, 1)])
            self.expect_failure(result[0], fragment)
            self.assertEqual(result[0]["commands"], [], name)
        digest_of = digest(tar_gz({"agent-desktop": self.desktop_payload(), "agent-desktop-macos-helper": b"#!/bin/sh\n# packaged helper\nexit 0\n"}))

        def occupied():
            seeded()
            (data / f"releases/v1.3.1-{digest_of[:12]}").mkdir(parents=True)

        result = self.compare(["agent-desktop"], [(occupied, 1)])
        self.expect_failure(result[0], "already exists but is not a complete current install; move it aside and rerun 'sh sync tools agent-desktop'")
        self.assertEqual(result[0]["commands"], [])

        def platform_check(platform: str, version: str):
            def prepare():
                self.use(platform)
                self.setenv("SYNC_TEST_MAC_VERSION", version)
                self.desktop_release()
            return prepare

        for platform, version, fragment in (("linux", "", "desktop installation supports macOS 27+ arm64, not linux/x86_64"),
                                            ("darwin", "26.9", "macOS 27 or newer is required"), ("darwin", "", "macOS 27 or newer is required"),
                                            ("darwin", "14.0", "macOS 27 or newer is required")):
            result = self.compare(["agent-desktop"], [(platform_check(platform, version), 1)])
            self.expect_failure(result[0], fragment)
            self.assertEqual(result[0]["commands"], [])
        for version in ("27", "27.0", "28.1", "100.0.1"):
            result = self.compare(["agent-desktop"], [(platform_check("darwin", version), 0)])
            self.assertEqual(self.states(result[0]), ["applied"], version)

    def test_agent_desktop_untrustworthy_bundles_are_reported_like_python(self):
        data = self.root / "home/.local/share/agent-desktop-native"
        release_dirs = lambda: sorted((data / "releases").iterdir())  # noqa: E731

        def helper() -> Path:
            return release_dirs()[0] / "bin/agent-desktop-macos-helper"

        def group_writable():
            helper().chmod(0o775)

        def read_only():
            helper().chmod(0o444)

        def unexecutable_helper():
            helper().chmod(0o644)

        def hardlinked():
            (self.root / "home/hard").hardlink_to(helper())

        def symlinked():
            target = helper().with_name("other")
            helper().rename(target)
            helper().symlink_to(target)

        def unexecutable_cli():
            (release_dirs()[0] / "bin/agent-desktop").chmod(0o644)

        def open_directory():
            (data / "releases").chmod(0o775)

        def missing_helper():
            helper().unlink()

        damages = {"group writable helper": group_writable, "read-only helper": read_only, "unexecutable helper": unexecutable_helper,
                   "hardlinked helper": hardlinked, "symlinked helper": symlinked, "unexecutable cli": unexecutable_cli,
                   "open directory": open_directory, "missing helper": missing_helper}
        unserved = lambda: (self.fixtures.pop(DESKTOP, None), self.publish())  # noqa: E731
        for name, damage in damages.items():
            self.addCleanup(lambda: (data / "releases").chmod(0o700) if (data / "releases").exists() else None)
            kept = self.compare(["agent-desktop"], [(self.desktop_release, 0), (lambda damage=damage: (damage(), unserved()), 1)])
            retried = self.compare(["agent-desktop"], [(self.desktop_release, 0), (damage, 1)])
            self.assertEqual(self.states(retried[1]), ["failed"], name)
            self.assertIn("is not a complete current install", self.details(retried[1])[0] + "\n".join(retried[1]["stderr"]), name)
            self.assertEqual(self.states(kept[1]), ["failed"], name)
            self.assertNotEqual(self.details(kept[1])[0], "installed", name)

    def test_agent_desktop_activation_failure_restores_everything_like_python(self):
        bin_dir = self.root / "home/.local/bin"
        data = self.root / "home/.local/share/agent-desktop-native"

        def read_only():
            self.desktop_release()
            bin_dir.mkdir(parents=True)
            bin_dir.chmod(0o555)

        self.addCleanup(lambda: bin_dir.chmod(0o755) if bin_dir.exists() else None)
        result = self.compare(["agent-desktop"], [(read_only, 1)])
        self.expect_failure(result[0], "install agent-desktop skipped: activation failed; previous install restored: [Errno 13] Permission denied: ")
        self.assertNotIn(".local/share/agent-desktop-native", result[0]["home"])
        self.assertNotIn(".local/bin/agent-desktop", result[0]["home"])
        self.assertEqual(data.exists(), False)

    def test_the_pinned_mirror_digests_match_python(self):
        recording = self.fixture.executor == "python"
        source = (SOURCE / ("installer.py" if recording else "sync_app_tools.xsh")).read_text()
        pinned = {}
        for artifact, constant in FILE_NAMES.items():
            assignment = f'"{artifact}": ' if recording else f"const {constant} = "
            found = re.search(assignment + r'"([0-9a-f]{64})"', source)
            assert found is not None, artifact
            pinned[artifact] = found[1]
        self.fixture.check(pinned)
        self.assertEqual(sorted(pinned), sorted(FILE_NAMES))


def load_tests(loader, standard_tests, pattern):
    """Run only this module's tests, not the ones the release base class already runs."""
    own = vars(XshAppToolsTests)
    return unittest.TestSuite(XshAppToolsTests(name) for name in loader.getTestCaseNames(XshAppToolsTests) if name in own)


if __name__ == "__main__":
    unittest.main()
