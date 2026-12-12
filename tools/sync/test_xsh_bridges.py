"""Replay the four bridge helpers' recorded outcomes and filesystem changes against sync_bridges.xsh."""

import hashlib
import json
import os
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import unittest
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Any, TypedDict, override

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import xsh_prepared  # noqa: E402
from xsh_prepared import Unchecked  # noqa: E402
XSH, XSH_BUILDLIB = xsh_prepared.runtime()
SCRIPTS = {"opencode": "opencode-worker.py", "mail": "mail_mcp.py", "claude": "claude-worker.py", "pi": "pi-worker.py"}
SHIM = {"type": "local", "command": ["pi-subagent-bridge", "mcp"], "codemode": False}
CLAUDE_ENTRY = {"type": "stdio", "command": "agent-mail", "args": ["mcp"]}
PI_ENTRY = {"command": "agent-mail", "args": ["mcp"], "exposure": "direct"}
OPENCODE_CONFIG = ".config/opencode/opencode.json"
OWNER = ".local/state/sync/opencode-mcp-owner.json"
SCHEMA = "https://opencode.ai/config.json"
SERVICES = {
    "stopped": 'if [ "$2" = status ]; then echo stopped; exit 0; fi\nexit 9\n',
    "running": 'if [ "$2" = status ]; then echo Running; exit 0; fi\nexit 0\n',
    "status-fails": 'echo "no daemon" >&2\nexit 3\n',
    "status-silent": "exit 3\n",
    "restart-fails": 'if [ "$2" = status ]; then echo running; exit 0; fi\necho "restart refused" >&2\nexit 4\n',
}


def node(server: str) -> dict[str, object]:
    return {"type": "local", "command": ["node", "--experimental-strip-types", server], "codemode": False}


def fingerprint(entry: object) -> str:
    return hashlib.sha256(json.dumps(entry, sort_keys=True, separators=(",", ":")).encode()).hexdigest()

BRIDGE = "pi-subagent-bridge"
LEGACY = "usr-opencode-worker"
HOSTS = {("darwin", "arm64"): ("darwin-arm64", "aarch64-apple-darwin"), ("linux", "x86_64"): ("linux-x64", "x86_64-unknown-linux-musl"),
         ("linux", "aarch64"): ("linux-arm64", "aarch64-unknown-linux-musl")}
WORKERS = {"claude": (".claude.json", ".local/state/sync/claude-mcp-owner.json", True),
           "pi": (".pi/agent/mcp.json", ".local/state/sync/pi-mcp-owner.json", False)}
STRIP = "--experimental-strip-types"


def host_platform() -> tuple[str, str]:
    return HOSTS[("darwin" if sys.platform == "darwin" else "linux", os.uname().machine)]


def worker_entry(helper: str, node_path: str, server: str, **extra: object) -> dict[str, object]:
    entry: dict[str, object] = {"type": "stdio"} if WORKERS[helper][2] else {}
    return {**entry, "command": node_path, "args": [STRIP, server], **extra}


class RuntimeChange(TypedDict, total=False):
    pin_change: Callable[[dict[str, Any]], object]
    receipt_change: Callable[[dict[str, Any]], object]
    pointer: str


def install_runtime(home: "Home", data: str = ".local/share", pin_change: Callable[[dict[str, Any]], object] | None = None,
                    receipt_change: Callable[[dict[str, Any]], object] | None = None, pointer: str | None = None) -> str:
    """Lay out a selected Pi closure receipt as sync leaves it, without the closure's files."""
    key, triple = host_platform()
    sha = "b" * 64
    pin = {"schema": 1, "release_url": "https://pi.example.test/release/", "builder_revision": "8" * 40, "profile": "headless-usr",
           "version": "1.8.0", "provenance_sha256": "a" * 64,
           "targets": {key: {"archive": f"pi-headless-usr-1.8.0-{triple}.tar.xz", "sha256": sha, "bytes": 10}}}
    if pin_change:
        pin_change(pin)
    receipt = {"pin": pin, "target": key, "files": {}}
    if receipt_change:
        receipt_change(receipt)
    home.json(f"{data}/pi-runtime/releases/{sha}/.usr-pi-release.json", receipt, indent=None)
    home.link(f"{data}/pi-runtime/current", pointer or f"releases/{sha}")
    return sha


Outcome = tuple[int, str, str]


class Home:
    def __init__(self, path: Path, usr: Path | None = None) -> None:
        self.path = path
        self.usr = usr
        self.owner_digests: dict[str, dict[str, str]] = {owner: {} for _, owner, _ in WORKERS.values()}

    @property
    def server(self) -> str:
        assert self.usr is not None
        return str(self.usr / "tools/pi-subagent-bridge/src/server.ts")

    @property
    def project(self) -> Path:
        assert self.usr is not None
        return self.usr / "tools/pi-subagent-bridge"

    def put(self, relative: str, content: str | bytes = "", mode: int | None = None) -> Path:
        target = self.path / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content if isinstance(content, bytes) else content.encode())
        if mode is not None:
            target.chmod(mode)
        return target

    def json(self, relative: str, value: object, mode: int | None = None, indent: int | None = 2) -> Path:
        return self.put(relative, json.dumps(value, indent=indent, ensure_ascii=False) + "\n", mode)

    def mkdir(self, relative: str) -> None:
        (self.path / relative).mkdir(parents=True, exist_ok=True)

    def link(self, relative: str, target: str | Path) -> None:
        (self.path / relative).parent.mkdir(parents=True, exist_ok=True)
        (self.path / relative).symlink_to(target)

    def opencode(self, servers: dict[str, object], **extra: object) -> Path:
        return self.json(OPENCODE_CONFIG, {**extra, "mcp": {"servers": servers}})


def normalized(text: str, home: str, usr: str) -> str:
    key, triple = host_platform()
    return text.replace(home, "<HOME>").replace(usr, "<USR>").replace(triple, "<TRIPLE>").replace(key, "<TARGET>")


def observe_owner_digests(home: Home) -> None:
    """Remember matching fingerprints from each step, including entries replaced or removed later."""
    if home.usr is None:
        return
    for config, owner, _ in WORKERS.values():
        path = home.path / config
        if path.is_symlink() or not path.is_file():
            continue
        try:
            document: object = json.loads(path.read_text(encoding="utf-8-sig"))
        except ValueError:
            continue
        servers = document.get("mcpServers") if isinstance(document, dict) else None
        if isinstance(servers, dict) and BRIDGE in servers:
            entry = servers.get(BRIDGE)
            portable = normalized(json.dumps(entry, sort_keys=True, separators=(",", ":")), str(home.path), str(home.usr))
            home.owner_digests[owner][fingerprint(entry)] = hashlib.sha256(portable.encode()).hexdigest()


def snapshot(home: Home, usr: Path, root: Path) -> dict[str, str]:
    home_token = f"$ROOT/{home.path.relative_to(root)}"
    usr_token = f"$ROOT/{usr.relative_to(root)}"

    def observed_tree(path: Path) -> dict[str, str]:
        return {name: f"special {stat.S_IFMT((path / name).lstat().st_mode):o}" if value.startswith("other ")
                else normalized(value, home_token, usr_token) for name, value in xsh_prepared.tree(path, root).items()}

    entries = observed_tree(home.path)
    if home.usr is not None:
        entries.update({f"usr/{name}": value for name, value in observed_tree(usr / "tools/pi-subagent-bridge").items()})
    for owner, digests in home.owner_digests.items():
        value = entries.get(owner, "")
        if value.startswith("file ") and " text:" in value:
            for actual, portable in digests.items():
                value = value.replace(f'"{actual}"', f'"{portable}"')
            entries[owner] = value
    return entries


Setup = Callable[[Home], object]


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class BridgeTests(unittest.TestCase):
    @override
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="usr-bridges-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.fixture = xsh_prepared.Fixture(self, self.root)
        self.usr = self.root / "usr"
        (self.usr / "tools/sync").mkdir(parents=True)
        if self.fixture.executor == "python":
            for name in (*SCRIPTS.values(), "harnesses.py", "pi_offline.py", "pi_release.py"):
                shutil.copy2(SOURCE / name, self.usr / "tools/sync" / name)
        (self.usr / "tools/pi-subagent-bridge/src").mkdir(parents=True)
        (self.usr / "tools/pi-subagent-bridge/src/server.ts").write_text("export {}\n")
        self.switches = json.loads((SOURCE.parents[1] / "harnesses.json").read_text())
        self.switches.update(claude=True, pi=True)
        self.rounds = 0
        self.server = str(self.usr / "tools/pi-subagent-bridge/src/server.ts")

    def environment(self, home: Path, extra: Mapping[str, str | None]) -> dict[str, str]:
        values = {key: value if value is None else type(value)(value.replace("<HOME>", str(home))) for key, value in extra.items()}
        return xsh_prepared.environment(self.root, {"PATH": f"{home}/bin:/usr/bin:/bin", "XDG_CACHE_HOME": None, **values}, home=home)

    def fresh_home(self, setup: Setup, service: str | None, worker_checkout: bool) -> Home:
        round_dir = self.root / f"round{self.rounds}"
        home = Home(round_dir / "home", round_dir / "usr" if worker_checkout else None)
        home.path.mkdir(parents=True)
        if home.usr is not None:
            shutil.copytree(self.usr, home.usr)
        if service:
            home.put("bin/opencode", f'#!/bin/sh\necho "$@" >> "$HOME/opencode.log"\n{SERVICES[service]}', 0o755)
        setup(home)
        return home

    def execute(self, home: Path, helper: str, action: list[str], extra: Mapping[str, str], usr: Path) -> Outcome:
        env = self.environment(home, extra)
        if self.fixture.executor == "python":
            command = [sys.executable, "-I", str(usr / "tools/sync" / SCRIPTS[helper]), *action]
            run_env = env
        else:
            command = [XSH, str(SOURCE / "test_bridges_driver.xsh"), "--", helper, *action]
            run_env = dict(env, XSH_MODULE_PATH=f"{XSH_BUILDLIB}:{SOURCE}", BRIDGE_ROOT=str(usr))
        done = subprocess.run(command, env=run_env, cwd=usr, text=True, capture_output=True, timeout=120, check=False)
        return done.returncode, normalized(done.stdout, str(home), str(usr)), normalized(done.stderr, str(home), str(usr))

    def play(self, setup: Setup, *steps: tuple[str, ...], service: str | None = "stopped", env: Mapping[str, str] | None = None,
             crash: bool = False, switches: dict[str, bool] | None = None, worker_checkout: bool = False) -> list[Outcome]:
        (self.usr / "harnesses.json").write_text(json.dumps(switches or self.switches))
        self.rounds += 1
        home = self.fresh_home(setup, service, worker_checkout)
        usr = home.usr or self.usr
        observe_owner_digests(home)
        observed: list[dict[str, object]] = []
        outcomes: list[Outcome] = []
        for helper, *action in steps:
            outcome = self.execute(home.path, helper, action, env or {}, usr)
            observe_owner_digests(home)
            state = snapshot(home, usr, self.root)
            if crash and outcome[0]:
                self.assertTrue(outcome[2].strip(), f"{helper} {action}")
                observed.append({"exit": outcome[0], "stdout": outcome[1], "last stderr line": outcome[2].strip().splitlines()[-1], "state": state})
            else:
                observed.append({"exit": outcome[0], "stdout": outcome[1], "stderr": outcome[2], "state": state})
            outcomes.append(outcome)
        self.fixture.check(observed)
        return outcomes

    def opencode_remove_and_verify(self, setup: Setup, service: str | None = "stopped", env: dict[str, str] | None = None) -> list[Outcome]:
        return self.play(setup, ("opencode", "verify-absent"), ("opencode", "remove"), ("opencode", "verify-absent"),
                         service=service, env=env)

    def test_usage_errors_exit_like_the_helpers(self):
        for steps in ((("opencode",), ("opencode", "sync"), ("opencode", "remove", "extra")),
                      (("mail",), ("mail", "reinstall"), ("mail", "check", "extra"))):
            outcomes = self.play(lambda home: None, *steps)
            self.assertEqual([item[0] for item in outcomes], [1, 1, 1] if steps[0][0] == "opencode" else [2, 2, 2])

    def test_opencode_absent_configuration_is_a_noop(self):
        outcomes = self.opencode_remove_and_verify(lambda home: None)
        self.assertEqual([item[0] for item in outcomes], [0, 0, 0])

    def test_opencode_removes_owned_registration_and_owner_record(self):
        def setup(home):
            home.opencode({"pi-subagent-bridge": SHIM, "other": {"type": "local", "command": ["other"]}}, theme="dark")
            home.json(OWNER, {"schema": 1, "fingerprint": "a" * 64})
        outcomes = self.opencode_remove_and_verify(setup)
        self.assertEqual([item[0] for item in outcomes], [1, 0, 0])
        self.assertIn("sync: unregistered pi-subagent-bridge", outcomes[1][1])

    def test_opencode_removes_both_names_in_sorted_order(self):
        def setup(home):
            home.opencode({"usr-opencode-worker": node(str(Path(home.path) / "usr/tools/opencode-worker/src/server.ts")),
                           "keep": {"command": ["keep"]}, "pi-subagent-bridge": node(self.server)})
        outcomes = self.opencode_remove_and_verify(setup)
        self.assertIn("unregistered pi-subagent-bridge, usr-opencode-worker", outcomes[1][1])

    def test_opencode_recognizes_node_servers_under_known_homes_and_names(self):
        def setup(home):
            home.opencode({"pi-subagent-bridge": node(f"{home.path}/usr/tools/pi-subagent-bridge/src/server.ts"),
                           "usr-opencode-worker": node("/Users/" + home.path.name + "/usr/tools/opencode-worker/src/server.ts")})
        outcomes = self.opencode_remove_and_verify(setup)
        self.assertEqual(outcomes[1][0], 0)

    def test_opencode_preserves_foreign_registrations(self):
        servers = {"pi-subagent-bridge": {"type": "remote", "url": "https://example.com"},
                   "usr-opencode-worker": node("/elsewhere/usr/tools/opencode-worker/src/server.ts")}
        for variant in ({"type": "local", "command": ["pi-subagent-bridge", "mcp"], "extra": 1},
                        {"type": "local", "command": ["pi-subagent-bridge", "mcp", "more"]},
                        {"type": "local", "command": ["pi-subagent-bridge", "mcp"], "codemode": True},
                        {"type": None, "command": ["pi-subagent-bridge", "mcp"]},
                        {"command": "pi-subagent-bridge"}, {"command": ["node", "--other", self.server]},
                        {"command": ["node", "--experimental-strip-types", "relative/tools/pi-subagent-bridge/src/server.ts"]},
                        {"command": ["node", "--experimental-strip-types", "/x/y.ts"]},
                        {"command": ["node", "--experimental-strip-types", 3]}, {"command": ["bash", "--experimental-strip-types", self.server]},
                        {"command": ["node", "a"]}, [1], None, "text"):
            with self.subTest(variant=variant):
                self.opencode_remove_and_verify(lambda home, variant=variant: home.opencode({**servers, "pi-subagent-bridge": variant}))

    def test_opencode_codemode_zero_counts_as_disabled(self):
        for codemode in (0, 0.0, None, False):
            entry = {"type": "local", "command": ["pi-subagent-bridge", "mcp"], "codemode": codemode}
            self.opencode_remove_and_verify(lambda home, entry=entry: home.opencode({"pi-subagent-bridge": entry}))

    def test_opencode_non_string_node_command_is_an_uncaught_type_error(self):
        for first in (7, None, True, 1.5, [], {}):
            entry = {"command": [first, "--experimental-strip-types", self.server]}
            outcomes = self.play(lambda home, entry=entry: home.opencode({"pi-subagent-bridge": entry}), ("opencode", "remove"), crash=True)
            self.assertEqual(outcomes[0][0], 1)

    def test_opencode_owner_record_adopts_an_unrecognized_server(self):
        entry = node("/opt/custom/tools/pi-subagent-bridge/src/server.ts")
        records = (
            {"schema": 1, "fingerprint": fingerprint(entry)},
            {"schema": 1.0, "fingerprint": fingerprint(entry)},
            {"schema": True, "fingerprint": fingerprint(entry)},
            {"schema": 1, "fingerprint": "b" * 64},
            {"schema": 1, "fingerprint": 1234567890123456789012345678901234567890123456789012345678901234},
            {"schema": 2, "fingerprint": fingerprint(entry)},
            {"fingerprint": fingerprint(entry)},
            {"schema": 1},
            {"schema": 1, "fingerprint": fingerprint(entry).upper()},
            {"schema": 1, "fingerprint": None},
            [1],
        )
        for record in records:
            with self.subTest(record=record):
                def setup(home, record=record):
                    home.opencode({"pi-subagent-bridge": entry})
                    home.json(OWNER, record)
                self.opencode_remove_and_verify(setup)

    def test_opencode_unreadable_owner_records(self):
        entry = node("/opt/custom/tools/pi-subagent-bridge/src/server.ts")

        def symlinked(home):
            home.opencode({"pi-subagent-bridge": entry})
            home.put("elsewhere.json", "{}")
            home.link(OWNER, f"{home.path}/elsewhere.json")

        def symlinked_without_candidates(home):
            home.opencode({"pi-subagent-bridge": SHIM})
            home.put("elsewhere.json", "{}")
            home.link(OWNER, f"{home.path}/elsewhere.json")

        def directory(home):
            home.opencode({"pi-subagent-bridge": entry})
            home.mkdir(OWNER)

        def dangling(home):
            home.opencode({})
            home.link(OWNER, "missing.json")

        def directory_with_owned_entry(home):
            home.opencode({"pi-subagent-bridge": SHIM})
            home.put(OWNER + "/inner", "x")

        for setup in (symlinked, symlinked_without_candidates, directory, dangling, directory_with_owned_entry):
            with self.subTest(setup=setup.__name__):
                self.opencode_remove_and_verify(setup)

    def test_opencode_empty_servers_cleanup_removes_the_sections_it_empties(self):
        cases = (
            {"mcp": {"servers": {"pi-subagent-bridge": SHIM}}},
            {"mcp": {"servers": {"pi-subagent-bridge": SHIM}, "keep": {"a": [1, 2]}}, "z": 1},
            {"a": 1, "mcp": {"servers": {"pi-subagent-bridge": SHIM}}, "b": 2},
            {"mcp": {"servers": {}}, "x": 1},
            {"mcp": {"servers": {}, "y": 1}},
            {"mcp": {"servers": {"other": {}}}},
        )
        for value in cases:
            with self.subTest(value=value):
                self.opencode_remove_and_verify(lambda home, value=value: home.json(OPENCODE_CONFIG, value, indent=None))

    def test_opencode_remove_without_a_servers_key_is_an_uncaught_key_error(self):
        for value in ({"mcp": {}}, {"mcp": {"other": 1}}, {"x": 1, "mcp": {"a": {}}}):
            with self.subTest(value=value):
                outcomes = self.play(lambda home, value=value: home.json(OPENCODE_CONFIG, value),
                                     ("opencode", "verify-absent"), ("opencode", "remove"), crash=True)
                self.assertEqual([item[0] for item in outcomes], [0, 1])
                self.assertIn("KeyError: 'servers'", outcomes[1][2])

    def test_opencode_remove_leaves_configurations_without_mcp_alone(self):
        for value in ({}, {"theme": "dark"}, {"theme": [1]}):
            with self.subTest(value=value):
                self.opencode_remove_and_verify(lambda home, value=value: home.json(OPENCODE_CONFIG, value, indent=4))

    def test_opencode_rejects_configurations_of_the_wrong_shape(self):
        for value in ([], "text", 3, None, {"mcp": []}, {"mcp": None}, {"mcp": {"servers": []}}, {"mcp": {"servers": None}},
                      {"mcp": {"servers": "x"}}):
            with self.subTest(value=value):
                outcomes = self.opencode_remove_and_verify(lambda home, value=value: home.json(OPENCODE_CONFIG, value))
                self.assertEqual([item[0] for item in outcomes], [1, 1, 1])

    def test_opencode_rejects_unparseable_configurations(self):
        for text in ("", "   \n", "{", "}", "[1, 2", "{'a': 1}", '{"a": 1,}', '{"a" 1}', '{"a": }', "nope", '{"a": 1} x', '{"a": 1}{',
                     '{"a": "unterminated', '{"a": "x\ty"}', '{"a": "bad \\q"}', '{"a": 01}', '{"a": [1,]}', '{"a": tru}',
                     "{\n  \"a\": 1,\n  // comment\n}\n", '{"a": 1,\n"b"}', '["a" "b"]', '{"a": "\\u12"}', '{"a": 1.}',
                     '{"a": -}', '{1: 2}', '[,]', '{,}', '{"é": nul}', '{"é": 1}  \n  x'):
            with self.subTest(text=text):
                outcomes = self.opencode_remove_and_verify(lambda home, text=text: home.put(OPENCODE_CONFIG, text))
                self.assertEqual(outcomes[1][0], 1)

    def test_opencode_byte_order_mark_is_accepted_in_configurations_and_refused_in_the_owner_record(self):
        bom = "\ufeff"

        def configuration(home):
            home.put(OPENCODE_CONFIG, bom + json.dumps({"mcp": {"servers": {"pi-subagent-bridge": SHIM}}, "a": 1}))

        def plain(home):
            home.put(OPENCODE_CONFIG, bom + "{}")

        def owner(home):
            home.opencode({"pi-subagent-bridge": node("/opt/custom/tools/pi-subagent-bridge/src/server.ts")})
            home.put(OWNER, bom + json.dumps({"schema": 1, "fingerprint": "a" * 64}))

        for setup in (configuration, plain, owner):
            with self.subTest(setup=setup.__name__):
                self.opencode_remove_and_verify(setup)

    def test_opencode_unreadable_configuration_and_owner_text(self):
        def directory(home):
            home.mkdir(OPENCODE_CONFIG)

        def invalid_owner(home):
            home.opencode({"pi-subagent-bridge": node("/opt/custom/tools/pi-subagent-bridge/src/server.ts")})
            home.put(OWNER, "{nope")

        for setup in (directory, invalid_owner):
            with self.subTest(setup=setup.__name__):
                self.opencode_remove_and_verify(setup)

    def test_opencode_edits_the_target_of_a_symlinked_configuration_and_keeps_its_mode(self):
        def setup(home):
            home.mkdir(".config/opencode")
            target = home.opencode({"pi-subagent-bridge": SHIM, "keep": {}}, theme="dark")
            target.rename(home.path / "dotfiles.json")
            (home.path / "dotfiles.json").chmod(0o640)
            home.link(OPENCODE_CONFIG, "../../dotfiles.json")

        def chained(home):
            home.put("real/opencode.json", json.dumps({"mcp": {"servers": {"pi-subagent-bridge": SHIM}}}), 0o600)
            home.link("middle.json", f"{home.path}/real/opencode.json")
            home.link(OPENCODE_CONFIG, f"{home.path}/middle.json")

        def dangling(home):
            home.link(OPENCODE_CONFIG, "nowhere/opencode.json")

        for build in (setup, chained, dangling):
            with self.subTest(build=build.__name__):
                self.opencode_remove_and_verify(build)

    def test_opencode_preserves_json_values_the_way_python_renders_them(self):
        text = ('{"mcp": {"servers": {"pi-subagent-bridge": {"type": "local", "command": ["pi-subagent-bridge", "mcp"]}}},\n'
                ' "unicode": "caf\\u00e9 \\ud83d\\ude00 é 😀", "esc": "a\\"b\\\\c\\n\\t\\u0001\\u007f/", "num": [1, -0, 1.50, 1e5, 2E-3, -0.0, 12345678901234567890, 0.1],\n'
                ' "dup": 1, "dup": 2, "empty": {}, "list": [], "nest": [[], [{}], {"a": [null, true, false]}], "é": 1}')
        outcomes = self.opencode_remove_and_verify(lambda home: home.put(OPENCODE_CONFIG, text))
        self.assertEqual(outcomes[1][0], 0)

    def test_opencode_service_restart_variants(self):
        def setup(home):
            home.opencode({"pi-subagent-bridge": SHIM})
            home.json(OWNER, {"schema": 1, "fingerprint": "c" * 64})
        for service in ("stopped", "running", "status-fails", "status-silent", "restart-fails", None):
            with self.subTest(service=service):
                outcomes = self.opencode_remove_and_verify(setup, service=service)
                self.assertEqual(outcomes[1][0], 1 if service and "fails" in service or service == "status-silent" else 0)

    def test_opencode_session_never_restarts_the_service(self):
        def setup(home):
            home.opencode({"pi-subagent-bridge": SHIM})
        outcomes = self.opencode_remove_and_verify(setup, service="running", env={"OPENCODE": "1"})
        self.assertIn("not restarting the service", outcomes[1][1])
        self.opencode_remove_and_verify(setup, service="running", env={"OPENCODE": ""})

    def test_opencode_service_lookup_follows_the_search_path(self):
        def setup(home):
            home.opencode({"pi-subagent-bridge": SHIM})
            home.put("other/opencode", "#!/bin/sh\necho elsewhere >> \"$HOME/opencode.log\"\necho stopped\n", 0o755)
            home.put("plain/opencode", "not executable\n", 0o644)
        for path in ("<HOME>/plain:<HOME>/other:<HOME>/bin", "<HOME>/plain:/usr/bin:/bin", "", "<HOME>/other:<HOME>/nonexistent"):
            with self.subTest(path=path):
                self.opencode_remove_and_verify(setup, service="running", env={"PATH": path})

    def test_mail_fresh_install_check_and_remove(self):
        outcomes = self.play(lambda home: None, ("mail", "check"), ("mail", "install"), ("mail", "install"), ("mail", "check"),
                             ("mail", "remove"), ("mail", "remove"))
        self.assertEqual([item[0] for item in outcomes], [1, 0, 0, 0, 0, 0])
        self.assertIn("registered agent-mail MCP server for Claude Code", outcomes[1][1])
        self.assertEqual(outcomes[2][1], "")

    def test_mail_enrolled_host_has_no_warning(self):
        def setup(home):
            home.put(".config/agent-mail/host.json", "{}")
        outcomes = self.play(setup, ("mail", "install"))
        self.assertEqual(outcomes[0][2], "")

        def unenrolled(home):
            home.put("elsewhere.json", "{}")
            home.link(".config/agent-mail/host.json", f"{home.path}/elsewhere.json")
        self.play(unenrolled, ("mail", "install"))
        self.play(lambda home: home.mkdir(".config/agent-mail/host.json"), ("mail", "install"))

    def test_mail_install_preserves_other_configuration_and_file_modes(self):
        def setup(home):
            home.json(".claude.json", {"mcpServers": {"other": {"command": "other", "args": []}},
                                       "projects": {"/repo": {"allowedTools": [], "n": 1.5}}, "ü": "é"}, 0o644)
            home.json(".pi/agent/mcp.json", {"settings": {"a": 1}, "mcpServers": {}}, 0o640)
        self.play(setup, ("mail", "install"), ("mail", "check"), ("mail", "remove"))

    def test_mail_install_appends_servers_to_documents_without_them(self):
        def setup(home):
            home.put(".claude.json", '{"a": 1}')
            home.put(".pi/agent/mcp.json", "{}")
        self.play(setup, ("mail", "install"), ("mail", "install"), ("mail", "remove"))

    def test_mail_equivalent_and_foreign_entries(self):
        equivalent = (
            {"command": "/opt/bin/agent-mail", "args": ["mcp"]},
            {"type": "stdio", "command": "agent-mail", "args": ["mcp"], "env": {}},
            {"type": "stdio", "command": "agent-mail/", "args": ["mcp"], "env": ""},
            {"command": "./agent-mail", "args": ["mcp"], "env": []},
            {"command": "agent-mail", "args": ["mcp"], "env": 0},
            {"command": "agent-mail", "args": ["mcp"], "env": False},
        )
        foreign = (
            {"command": "someone-elses-mail", "args": ["serve"]}, {"command": "agent-mail", "args": ["mcp", "x"]},
            {"command": "agent-mail", "args": []}, {"command": "agent-mail"}, {"args": ["mcp"]},
            {"type": "http", "command": "agent-mail", "args": ["mcp"]}, {"type": None, "command": "agent-mail", "args": ["mcp"]},
            {"command": "agent-mail", "args": ["mcp"], "env": {"A": "b"}}, {"command": "agent-mail", "args": ["mcp"], "env": 1},
            {"command": "agent-mail", "args": ["mcp"], "cwd": "/"}, {"command": ["agent-mail"], "args": ["mcp"]},
            {"command": "agent-mail", "args": "mcp"}, [1], "text", 5, True,
        )
        for entry in equivalent:
            with self.subTest(equivalent=entry):
                def setup(home, entry=entry):
                    home.json(".claude.json", {"mcpServers": {"agent-mail": entry}})
                    home.json(".pi/agent/mcp.json", {"mcpServers": {"agent-mail": entry}})
                outcomes = self.play(setup, ("mail", "check"), ("mail", "install"), ("mail", "check"), ("mail", "remove"))
                self.assertEqual([item[0] for item in outcomes], [1, 0, 0, 0])
        for entry in foreign:
            with self.subTest(foreign=entry):
                def setup(home, entry=entry):
                    home.json(".claude.json", {"mcpServers": {"agent-mail": entry}})
                outcomes = self.play(setup, ("mail", "check"), ("mail", "install"), ("mail", "remove"))
                self.assertEqual([item[0] for item in outcomes], [1, 1, 1])

    def test_mail_null_entries_count_as_absent(self):
        def setup(home):
            home.put(".claude.json", '{"mcpServers": {"agent-mail": null, "claude-intercom": null, "z": 1}}')
            home.put(".pi/agent/mcp.json", '{"mcpServers": {"agent-mail": null}}')
        self.play(setup, ("mail", "check"), ("mail", "remove"), ("mail", "install"), ("mail", "check"))

    def test_mail_retired_intercom_registrations(self):
        shims = ("claude-intercom-mcp", "cci", "ccim", "coi", "codex-intercom-mcp", "claude-intercom-hook")
        retired = [{"command": f"/home/x/.local/bin/{name}", "args": []} for name in shims]
        retired += [{"command": "node", "args": ["/x/agent-intercom-claude/dist/claude-server.mjs"]},
                    {"command": "/usr/bin/node", "args": ["/x/agent-intercom-claude/dist/claude-server.mjs"]}]
        foreign = [{"command": "node", "args": ["/x/other.mjs"]}, {"command": "node", "args": []}, {"command": "node", "args": [1]},
                   {"command": "node", "args": ["a", "b"]}, {"command": "other"}, {"command": 4}, {"args": []}, [1], "text"]
        for entry in retired:
            with self.subTest(retired=entry):
                def setup(home, entry=entry):
                    home.json(".claude.json", {"mcpServers": {"claude-intercom": entry, "agent-mail": CLAUDE_ENTRY}})
                    home.json(".pi/agent/mcp.json", {"mcpServers": {"claude-intercom": entry}})
                outcomes = self.play(setup, ("mail", "check"), ("mail", "install"), ("mail", "check"))
                self.assertEqual([item[0] for item in outcomes], [1, 0, 0])
        for entry in foreign:
            with self.subTest(foreign=entry):
                def setup(home, entry=entry):
                    home.json(".claude.json", {"mcpServers": {"claude-intercom": entry, "agent-mail": CLAUDE_ENTRY}})
                    home.json(".pi/agent/mcp.json", {"mcpServers": {"agent-mail": PI_ENTRY}})
                self.play(setup, ("mail", "check"), ("mail", "install"), ("mail", "remove"))

    def test_mail_remove_only_retired_entries_drops_empty_servers(self):
        def setup(home):
            home.json(".claude.json", {"x": 1, "mcpServers": {"claude-intercom": {"command": "cci"}}, "y": 2})
        self.play(setup, ("mail", "remove"), ("mail", "remove"))

    def test_mail_switches_select_the_harnesses(self):
        for claude, pi in ((True, False), (False, True), (False, False)):
            with self.subTest(claude=claude, pi=pi):
                self.play(lambda home: None, ("mail", "check"), ("mail", "install"), ("mail", "check"), ("mail", "remove"),
                          switches=dict(self.switches, claude=claude, pi=pi))

    def test_mail_malformed_and_misshapen_configurations(self):
        texts = ("", "{", "{nope}", "[]", "3", "null", '{"mcpServers": []}', '{"mcpServers": null}', '{"mcpServers": 1}', "{'a': 1}",
                 '{"a": 1,}', '{"mcpServers": {"agent-mail": }}', '{"a": 1} {', '{"mcpServers": {"agent-mail": {"command": "x",}}}')
        for text in texts:
            for target in (".claude.json", ".pi/agent/mcp.json"):
                with self.subTest(text=text, target=target):
                    outcomes = self.play(lambda home, text=text, target=target: home.put(target, text),
                                         ("mail", "check"), ("mail", "install"), ("mail", "remove"))
                    self.assertEqual(outcomes[1][0], 1)

    def test_mail_byte_order_marks_are_accepted_in_configurations(self):
        def setup(home):
            home.put(".claude.json", "\ufeff" + json.dumps({"mcpServers": {"other": {}}}))
            home.put(".pi/agent/mcp.json", "\ufeff{}")
        self.play(setup, ("mail", "check"), ("mail", "install"), ("mail", "check"), ("mail", "remove"))

    def test_mail_symlinked_and_unreadable_configurations_are_refused(self):
        def link(target):
            def setup(home):
                home.put("elsewhere.json", "{}")
                home.link(target, f"{home.path}/elsewhere.json")
            return setup

        def directory(home):
            home.mkdir(".claude.json")

        for setup in (link(".claude.json"), link(".pi/agent/mcp.json"), link(".config/opencode/opencode.jsonc"), directory):
            with self.subTest(setup=setup):
                outcomes = self.play(setup, ("mail", "check"), ("mail", "install"), ("mail", "remove"))
                self.assertEqual(outcomes[1][0], 1)

    def test_mail_removes_only_launchers_that_belong_to_intercom(self):
        def setup(home):
            home.put(".local/bin/claude-intercom-mcp", '#!/bin/sh\nexec node "/x/agent-intercom-claude/dist/claude-server.mjs" "$@"\n', 0o755)
            home.put(".local/bin/claude-intercom-hook", "// agent-intercom hook\n", 0o755)
            home.put(".local/bin/claude-intercom-worker", "plain claude-intercom text\n")
            home.put(".local/bin/cci", "#!/bin/sh\necho mine\n", 0o755)
            home.put(".local/bin/codex-intercom-mcp", "codex-server.mjs and codex-intercom\n")
            home.put(".local/bin/coi", b"\xff\xfe binary " + b"x" * 70000)
            home.mkdir(".local/bin/codex-intercom-bridge")
            home.link(".local/bin/ccim", f"{home.path}/.local/share/agent-intercom/agent-intercom-claude/dist/claude-server.mjs")
            home.put(".local/bin/unrelated", "keep\n")
        outcomes = self.play(setup, ("mail", "install"), ("mail", "check"), ("mail", "remove"))
        self.assertIn("keeping unrecognized launcher", outcomes[0][2])

    def test_mail_launcher_links(self):
        def setup(home):
            home.link(".local/bin/cci", "/usr/bin/true")
            home.link(".local/bin/ccim", "dangling-agent-intercom")
            home.link(".local/bin/coi", "/nonexistent-target")
            home.put("note.txt", "claude-intercom\n")
            home.link(".local/bin/codex-intercom-bridge", f"{home.path}/note.txt")
        self.play(setup, ("mail", "check"), ("mail", "install"), ("mail", "check"))

    def legacy_installation(self, home: Home) -> None:
        root = home.path / ".local/share/agent-intercom"
        for name in ("agent-intercom-claude", "agent-intercom-codex"):
            home.put(f".local/share/agent-intercom/{name}/package.json", json.dumps({"name": f"@dataforxyz/{name}"}))
            home.put(f".local/share/agent-intercom/{name}/dist/claude-server.mjs", "// companion\n")
        home.put(".local/share/agent-intercom/agent-intercom-claude/.usr-companion.json",
                 json.dumps({"companion": "agent-intercom-claude", "pin": {}, "files": {}}))
        home.json(".claude.json", {"mcpServers": {"claude-intercom": {
            "command": str(home.path / ".local/bin/claude-intercom-mcp"), "args": []}}})
        home.put(".local/bin/claude-intercom-mcp", f'#!/bin/sh\nexec node "{root}/agent-intercom-claude/dist/claude-server.mjs" "$@"\n', 0o755)
        home.link(".local/bin/ccim", root / "agent-intercom-claude/dist/claude-server.mjs")
        home.put(".local/bin/claude-intercom-hook", "#!/usr/bin/env node\n// agent-intercom hook\n", 0o755)
        home.json(".pi/agent/intercom/config.json", {"brokerCommand": "node", "brokerArgs": [], "inboundTrigger": "never",
                                                       "confirmSend": True, "usrBrokerProfile": "headless-usr"})
        home.json(".config/opencode/opencode.jsonc", {"$schema": SCHEMA, "plugins": [str(root / "agent-intercom-opencode")]})

    def test_mail_migration_retires_the_whole_intercom_installation(self):
        outcomes = self.play(self.legacy_installation, ("mail", "check"), ("mail", "install"), ("mail", "check"))
        self.assertEqual([item[0] for item in outcomes], [1, 0, 0])
        self.assertIn("removed retired OpenCode Intercom plugin registration", outcomes[1][1])

    def test_mail_remove_retires_the_installation_too(self):
        outcomes = self.play(self.legacy_installation, ("mail", "remove"), ("mail", "check"))
        self.assertEqual([item[0] for item in outcomes], [0, 1])

    def test_mail_install_trees_with_receipts_manifests_and_foreign_contents(self):
        def setup(home):
            self.legacy_installation(home)
            base = ".local/share/agent-intercom"
            home.put(f"{base}/agent-intercom-codex/package.json", "{not json")
            home.put(f"{base}/agent-intercom-opencode/package.json", json.dumps({"name": "@dataforxyz/other"}))
            home.put(f"{base}/agent-intercom-claude/.usr-companion.json", json.dumps({"companion": "someone"}))
            home.put(f"{base}/agent-intercom-claude/package.json", json.dumps({"name": "@dataforxyz/agent-intercom-claude"}))
            home.put(f"{base}/notes/keep.txt", "keep\n")
            home.put(f"{base}/loose.txt", "loose\n")
            home.link(f"{base}/agent-intercom-claude/dist/loop", "..")
            home.put(f"{base}/agent-intercom-claude/dist/deep/a/b.txt", "x")
        self.play(setup, ("mail", "install"), ("mail", "check"), ("mail", "install"))

    def test_mail_install_removes_trees_by_receipt_alone(self):
        def setup(home):
            for name in ("agent-intercom-claude", "agent-intercom-codex", "agent-intercom-opencode"):
                home.put(f".local/share/agent-intercom/{name}/.usr-companion.json", json.dumps({"companion": name}))
                home.put(f".local/share/agent-intercom/{name}/sub/file", "x")
        outcomes = self.play(setup, ("mail", "install"), ("mail", "check"))
        self.assertEqual(outcomes[1][0], 0)

    def test_mail_install_install_root_oddities(self):
        def symlinked_root(home):
            home.mkdir("elsewhere")
            home.link(".local/share/agent-intercom", f"{home.path}/elsewhere")

        def symlinked_tree(home):
            home.mkdir("elsewhere")
            home.link(".local/share/agent-intercom/agent-intercom-claude", f"{home.path}/elsewhere")

        def file_tree(home):
            home.put(".local/share/agent-intercom/agent-intercom-claude", "file")

        def file_root(home):
            home.put(".local/share/agent-intercom", "file")

        def empty_root(home):
            home.mkdir(".local/share/agent-intercom")

        for setup in (symlinked_root, symlinked_tree, file_tree, file_root, empty_root):
            with self.subTest(setup=setup.__name__):
                self.play(setup, ("mail", "check"), ("mail", "install"), ("mail", "check"))

    def test_mail_pi_broker_state_and_foreign_contents(self):
        message = "0" * 64 + ".json"

        def setup(home):
            self.legacy_installation(home)
            for name in ("broker-access.json", "broker-admin.json"):
                home.put(f".pi/agent/intercom/{name}", "{}")
            for name in ("inbox", "outbox"):
                home.put(f".pi/agent/intercom/{name}/{message}", "{}")
            home.mkdir(".pi/agent/intercom/opencode-control")

        def foreign(home):
            self.legacy_installation(home)
            home.put(".pi/agent/intercom/inbox/notes.txt", "mine\n")
            home.mkdir(".pi/agent/intercom/broker-access.json")
            home.put(".pi/agent/intercom/other.txt", "mine\n")
            home.put(".pi/agent/intercom/outbox/" + "A" * 64 + ".json", "{}")
            home.mkdir(".pi/agent/intercom/opencode-control/sub")
            home.link(".pi/agent/intercom/broker-admin.json", "config.json")

        for build in (setup, foreign):
            with self.subTest(build=build.__name__):
                self.play(build, ("mail", "install"), ("mail", "check"), ("mail", "remove"))

    def test_mail_pi_socket_state_is_removed(self):
        def setup(home):
            self.legacy_installation(home)
            location = home.path / ".pi/agent/intercom/remote-gateway.sock"
            previous = os.getcwd()
            try:
                os.chdir(location.parent)
                with socket.socket(socket.AF_UNIX) as server:
                    server.bind(location.name)
            finally:
                os.chdir(previous)
            self.assertTrue(stat.S_ISSOCK(location.lstat().st_mode))
            home.put(".pi/agent/intercom/inbox", "a file, not a directory")
        outcomes = self.play(setup, ("mail", "install"), ("mail", "check"))
        self.assertEqual(outcomes[1][0], 1)

    def test_mail_pi_configuration_variants(self):
        variants = ("{}", "[]", "{nope", '{"brokerArgs": []}', '{"other": 1}', "", '{"usrBrokerProfile": null}')
        for text in variants:
            with self.subTest(text=text):
                self.play(lambda home, text=text: home.put(".pi/agent/intercom/config.json", text),
                          ("mail", "install"), ("mail", "check"), ("mail", "remove"))

        def directory(home):
            home.mkdir(".pi/agent/intercom/config.json")

        def symlinked_config(home):
            home.put("elsewhere.json", "{}")
            home.link(".pi/agent/intercom/config.json", f"{home.path}/elsewhere.json")

        def symlinked_directory(home):
            home.mkdir("elsewhere")
            home.link(".pi/agent/intercom", f"{home.path}/elsewhere")

        def file_directory(home):
            home.put(".pi/agent/intercom", "file")

        for setup in (directory, symlinked_config, symlinked_directory, file_directory):
            with self.subTest(setup=setup.__name__):
                self.play(setup, ("mail", "install"), ("mail", "check"), ("mail", "remove"))

    def test_mail_legacy_opencode_plugin_registration(self):
        root = "<HOME>/.local/share/agent-intercom"
        cases = (
            {"$schema": SCHEMA, "plugins": [f"{root}/agent-intercom-opencode"]},
            {"$schema": SCHEMA, "plugins": [f"{root}/agent-intercom-opencode/dist/x.mjs", "/opt/custom-plugin.mjs"]},
            {"$schema": SCHEMA, "plugins": [f"{root}/agent-intercom-opencode/dist/x.js"]},
            {"$schema": SCHEMA, "plugins": [f"{root}/agent-intercom-opencode/sub/x.mjs"]},
            {"$schema": SCHEMA, "plugins": [f"{root}/agent-intercom-opencode"], "theme": "dark"},
            {"plugins": [f"{root}/agent-intercom-opencode"]},
            {"$schema": "https://other", "plugins": [f"{root}/agent-intercom-opencode"]},
            {"$schema": SCHEMA, "plugins": []}, {"$schema": SCHEMA}, {"$schema": SCHEMA, "plugins": "x"},
            {"$schema": SCHEMA, "plugins": [1]}, {"$schema": SCHEMA, "plugins": {}}, {"$schema": SCHEMA, "plugins": [None]},
            {"plugins": [f"{root}/agent-intercom-opencode", "z", f"{root}/agent-intercom-opencode"], "$schema": SCHEMA},
            [], {},
        )
        for value in cases:
            with self.subTest(value=value):
                def setup(home, value=value):
                    text = json.dumps(value, indent=2).replace("<HOME>", str(home.path))
                    home.put(".config/opencode/opencode.jsonc", text + "\n", 0o640)
                self.play(setup, ("mail", "install"), ("mail", "check"), ("mail", "remove"))

    def test_mail_legacy_opencode_configuration_failures(self):
        for text in ("", "{", "// c\n{}", '{"plugins": [}'):
            with self.subTest(text=text):
                self.play(lambda home, text=text: home.put(".config/opencode/opencode.jsonc", text),
                          ("mail", "install"), ("mail", "remove"))

    def test_mail_environment_must_be_absolute(self):
        for extra in ({"HOME": Unchecked("relative/home")}, {"HOME": Unchecked("")}, {"XDG_DATA_HOME": "relative"},
                      {"XDG_CONFIG_HOME": "relative"}, {"XDG_DATA_HOME": ""}, {"XDG_CONFIG_HOME": ""}):
            with self.subTest(extra=extra):
                outcomes = self.play(lambda home: None, ("mail", "check"), ("mail", "install"), ("mail", "remove"), env=extra)
                self.assertTrue(any(item[0] for item in outcomes))

    def test_mail_environment_overrides_relocate_the_data_and_config_roots(self):
        def setup(home):
            home.put("data/agent-intercom/agent-intercom-claude/.usr-companion.json", json.dumps({"companion": "agent-intercom-claude"}))
            home.put("conf/agent-mail/host.json", "{}")
            home.json("conf/opencode/opencode.jsonc", {"$schema": SCHEMA, "plugins": [str(home.path / "data/agent-intercom/agent-intercom-opencode")]})
        self.play(setup, ("mail", "install"), ("mail", "check"),
                  env={"XDG_DATA_HOME": "<HOME>/data", "XDG_CONFIG_HOME": "<HOME>/conf"})

    def test_mail_home_with_extra_slashes_is_normalized(self):
        self.play(self.legacy_installation, ("mail", "install"), ("mail", "check"), env={"HOME": "<HOME>//", "XDG_DATA_HOME": "<HOME>/./.local//share/"})

    def test_mail_check_failure_modes(self):
        def claude_only(home):
            home.json(".claude.json", {"mcpServers": {"agent-mail": CLAUDE_ENTRY}})

        def both_but_shim(home):
            claude_only(home)
            home.json(".pi/agent/mcp.json", {"mcpServers": {"agent-mail": PI_ENTRY}})
            home.put(".local/bin/cci", "agent-intercom\n")

        def both_but_root(home):
            claude_only(home)
            home.json(".pi/agent/mcp.json", {"mcpServers": {"agent-mail": PI_ENTRY}})
            home.mkdir(".local/share/agent-intercom")

        def both_but_pi_directory(home):
            claude_only(home)
            home.json(".pi/agent/mcp.json", {"mcpServers": {"agent-mail": PI_ENTRY}})
            home.mkdir(".pi/agent/intercom")

        def both_but_foreign_shim(home):
            claude_only(home)
            home.json(".pi/agent/mcp.json", {"mcpServers": {"agent-mail": PI_ENTRY}})
            home.put(".local/bin/cci", "mine\n")

        def retired_listed(home):
            home.json(".claude.json", {"mcpServers": {"agent-mail": CLAUDE_ENTRY, "claude-intercom": {"command": "cci"}}})
            home.json(".pi/agent/mcp.json", {"mcpServers": {"agent-mail": PI_ENTRY}})

        def clean(home):
            claude_only(home)
            home.json(".pi/agent/mcp.json", {"mcpServers": {"agent-mail": PI_ENTRY}})

        expected = {claude_only: 1, both_but_shim: 1, both_but_root: 1, both_but_pi_directory: 1, both_but_foreign_shim: 0,
                    retired_listed: 1, clean: 0}
        for setup, status in expected.items():
            with self.subTest(setup=setup.__name__):
                outcomes = self.play(setup, ("mail", "check"))
                self.assertEqual(outcomes[0][0], status)

    def worker(self, setup: Setup, *steps: tuple[str, ...], on: bool = True, env: Mapping[str, str] | None = None,
               crash: bool = False) -> list[Outcome]:
        return self.play(setup, *steps, service=None, worker_checkout=True, switches={**self.switches, BRIDGE: on}, env=env, crash=crash)

    def worker_config(self, home: Home, helper: str, servers: object, **extra: object) -> Path:
        return home.json(WORKERS[helper][0], {**extra, "mcpServers": servers})

    def test_workers_install_check_plan_and_remove_cycle(self):
        def setup(home):
            home.put("bin/node", "#!/bin/sh\n", 0o755)
            install_runtime(home)
        for helper in WORKERS:
            with self.subTest(helper=helper):
                actions = (("check", "--core"), ("plan", "--core"), ("plan",), ("check",), ("install", "--core"), ("check", "--core"),
                           ("plan", "--core"), ("check",), ("install",), ("plan",), ("check",), ("install",), ("remove",), ("remove",),
                           ("check", "--core"))
                outcomes = self.worker(setup, *[(helper, *action) for action in actions])
                self.assertEqual([item[0] for item in outcomes], [1, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1])
                self.assertIn(f"sync: registered {BRIDGE} for {'Claude Code' if helper == 'claude' else 'Pi'}", outcomes[4][1])
                self.assertIn("OFFLINE: link vendored Pi SDK and extensions", outcomes[2][1])
                self.assertEqual(outcomes[10][1], f"ok: {BRIDGE} MCP and dependency current\n")
                self.assertIn(f"sync: unregistered {BRIDGE}", outcomes[12][1])
                self.assertEqual(outcomes[13][1], "")

    def test_workers_refuse_a_missing_runtime(self):
        for helper in WORKERS:
            with self.subTest(helper=helper):
                outcomes = self.worker(lambda home: home.put("bin/node", "#!/bin/sh\n", 0o755), (helper, "install"), (helper, "install", "--core"))
                self.assertEqual([item[0] for item in outcomes], [1, 0])
                self.assertIn("Pi runtime is not installed; run sh sync tools pi", outcomes[0][2])

    @unittest.skipIf(shutil.which("node", path="/usr/bin:/bin"), "this host has Node.js on the system path, so a home cannot lack it")
    def test_workers_refuse_a_missing_node(self):
        for helper in WORKERS:
            with self.subTest(helper=helper):
                outcomes = self.worker(install_runtime, (helper, "plan"), (helper, "install"), (helper, "install", "--core"), (helper, "check", "--core"))
                self.assertEqual([item[0] for item in outcomes], [0, 1, 1, 1])
                self.assertIn("Node.js is missing", outcomes[1][2])

    def test_workers_disabled_bridge_reports_and_unregisters(self):
        for helper in WORKERS:
            owner = WORKERS[helper][1]
            for label in ("clean", "registered", "legacy only", "owner only", "null entries"):
                with self.subTest(helper=helper, case=label):
                    def setup(home, label=label, helper=helper, owner=owner):
                        entry = worker_entry(helper, "node", home.server)
                        servers = {"registered": {BRIDGE: entry}, "legacy only": {LEGACY: entry},
                                   "null entries": {BRIDGE: None, LEGACY: None}}.get(label)
                        if servers is not None:
                            self.worker_config(home, helper, {**servers, "keep": {"command": "keep"}})
                        if label in ("registered", "owner only"):
                            home.json(owner, {"schema": 1, "fingerprint": "a" * 64})
                    steps = [(helper, action) for action in ("plan", "check", "install", "check", "remove")]
                    outcomes = self.worker(setup, *steps, on=False)
                    pending = label in ("registered", "legacy only", "owner only")
                    self.assertEqual([item[0] for item in outcomes], [0, 1, 0, 0, 0] if pending else [0, 0, 0, 0, 0])
                    self.assertEqual(f"MCP: unregister disabled {BRIDGE}\n" in outcomes[0][1], pending)

    def test_workers_migrate_an_owned_legacy_registration(self):
        for helper in WORKERS:
            for both in ("legacy only", "outdated and legacy", "current and legacy"):
                with self.subTest(helper=helper, both=both):
                    def setup(home, both=both, helper=helper):
                        home.put("bin/node", "#!/bin/sh\n", 0o755)
                        legacy = worker_entry(helper, f"{home.path}/old/bin/node", f"{home.path}/usr/tools/opencode-worker/src/server.ts")
                        servers = {LEGACY: legacy, "keep": {"command": "keep"}}
                        if both != "legacy only":
                            node_path = f"{home.path}/old/bin/node" if both == "outdated and legacy" else f"{home.path}/bin/node"
                            servers = {BRIDGE: worker_entry(helper, node_path, home.server), **servers}
                        self.worker_config(home, helper, servers, theme="dark")
                    steps = [(helper, action, "--core") for action in ("check", "plan", "install", "check", "install")]
                    outcomes = self.worker(setup, *steps)
                    self.assertEqual([item[0] for item in outcomes], [1, 0, 0, 0, 0])
                    self.assertIn(f"MCP: migrate owned {LEGACY} to {BRIDGE}", outcomes[1][1])

    def test_workers_leave_foreign_registrations_alone(self):
        foreign = [{"command": "other"}, {}, [], "text", 0, False, {"command": "node", "args": [STRIP, "/elsewhere/server.ts"]},
                   {"command": "node", "args": [STRIP, "relative/tools/pi-subagent-bridge/src/server.ts"]},
                   {"command": "node", "args": [STRIP, "/x/tools/pi-subagent-bridge/src/server.ts"]}]
        for helper in WORKERS:
            for variant in foreign:
                for name in (BRIDGE, LEGACY):
                    with self.subTest(helper=helper, variant=variant, name=name):
                        outcomes = self.worker(lambda home, variant=variant, name=name, helper=helper: self.worker_config(home, helper, {name: variant}),
                                               (helper, "check", "--core"), (helper, "install", "--core"), (helper, "remove"))
                        self.assertEqual([item[0] for item in outcomes], [1, 1, 1])
                    with self.subTest(helper=helper, variant=variant, name=name, enabled=False):
                        outcomes = self.worker(lambda home, variant=variant, name=name, helper=helper: self.worker_config(home, helper, {name: variant}),
                                               (helper, "plan"), (helper, "install"), on=False)
                        self.assertEqual([item[0] for item in outcomes], [1, 1])

    def test_workers_recognize_owned_entries(self):
        def variants(helper: str, home: Home) -> dict[str, object]:
            good = worker_entry(helper, "node", home.server)
            other = f"{home.path}/usr/tools/opencode-worker/src/server.ts"
            return {
                "good": good, "path node": {**good, "command": "/opt/bin/node"}, "falsy env": {**good, "env": {}},
                "zero env": {**good, "env": 0}, "env": {**good, "env": {"A": "1"}}, "string env": {**good, "env": "x"},
                "extra key": {**good, "extra": 1}, "other server": {**good, "args": [STRIP, other]},
                "home server": {**good, "args": [STRIP, f"/Users/{home.path.name}/usr/tools/pi-subagent-bridge/src/server.ts"]},
                "wrong flag": {**good, "args": ["--other", home.server]}, "three args": {**good, "args": [STRIP, home.server, "x"]},
                "one arg": {**good, "args": [STRIP]}, "args text": {**good, "args": STRIP}, "command number": {**good, "command": 7},
                "command list": {**good, "command": ["node"]}, "bash": {**good, "command": "bash"}, "no command": {k: v for k, v in good.items() if k != "command"},
                "no args": {k: v for k, v in good.items() if k != "args"}, "server number": {**good, "args": [STRIP, 3]},
                "sse": {**good, "type": "sse"}, "null type": {**good, "type": None}, "stdio type": {**good, "type": "stdio"},
                "no type": {k: v for k, v in good.items() if k != "type"}, "trailing slash command": {**good, "command": "/opt/node/"},
                "empty command": {**good, "command": ""}, "non-absolute server": {**good, "args": [STRIP, "tools/pi-subagent-bridge/src/server.ts"]},
                "server suffix": {**good, "args": [STRIP, "/opt/custom/tools/pi-subagent-bridge/src/server.ts"]},
            }
        names = list(variants("pi", Home(Path("/x/y"), Path("/z"))))
        for helper in WORKERS:
            for name in names:
                with self.subTest(helper=helper, variant=name):
                    self.worker(lambda home, name=name, helper=helper: self.worker_config(home, helper, {BRIDGE: variants(helper, home)[name]}),
                                (helper, "remove"))

    def test_workers_record_ownership_of_a_current_registration(self):
        for helper in WORKERS:
            owner = WORKERS[helper][1]
            records = {"none": None, "stale": {"schema": 1, "fingerprint": "c" * 64}, "invalid": {"schema": 1, "fingerprint": "zz"},
                       "fresh": "MATCH"}
            for label, record in records.items():
                with self.subTest(helper=helper, record=label):
                    def setup(home, record=record, helper=helper, owner=owner):
                        home.put("bin/node", "#!/bin/sh\n", 0o755)
                        entry = worker_entry(helper, f"{home.path}/bin/node", home.server)
                        self.worker_config(home, helper, {BRIDGE: entry})
                        if record is not None:
                            home.json(owner, {"schema": 1, "fingerprint": fingerprint(entry)} if record == "MATCH" else record)
                    outcomes = self.worker(setup, (helper, "check", "--core"), (helper, "plan", "--core"), (helper, "install", "--core"),
                                           (helper, "check", "--core"))
                    self.assertEqual(outcomes[0][0], 0 if label == "fresh" else 1)

    def test_workers_replace_owned_entries_that_differ_from_the_desired_one(self):
        for helper in WORKERS:
            def variants(home, helper=helper):
                good = worker_entry(helper, f"{home.path}/bin/node", home.server)
                return {"falsy env": {**good, "env": {}}, "zero env": {**good, "env": 0}, "null env": {**good, "env": None},
                        "other node": {**good, "command": "/old/bin/node"}, "path suffix": {**good, "command": f"{home.path}/bin/node/"},
                        "args": {**good, "args": [STRIP, f"{home.path}/usr/tools/opencode-worker/src/server.ts"]},
                        "no type": {key: value for key, value in good.items() if key != "type"}, "plain": good}
            for name in variants(Home(Path("/x/y"), Path("/z"))):
                with self.subTest(helper=helper, variant=name):
                    def setup(home, name=name, helper=helper, variants=variants):
                        home.put("bin/node", "#!/bin/sh\n", 0o755)
                        self.worker_config(home, helper, {BRIDGE: variants(home)[name]})
                        home.json(WORKERS[helper][1], {"schema": 1, "fingerprint": fingerprint(variants(home)[name])})
                    self.worker(setup, (helper, "check", "--core"), (helper, "plan", "--core"), (helper, "install", "--core"),
                                (helper, "check", "--core"), (helper, "plan", "--core"))

    def test_workers_adopt_unrecognized_servers_through_the_owner_record(self):
        custom = "/opt/custom/tools/pi-subagent-bridge/src/server.ts"
        records = ({"schema": 1, "fingerprint": "MATCH"}, {"schema": True, "fingerprint": "MATCH"}, {"schema": 1.0, "fingerprint": "MATCH"},
                   {"schema": 1, "fingerprint": "b" * 64}, {"schema": 2, "fingerprint": "MATCH"}, {"fingerprint": "MATCH"},
                   {"schema": 1}, {"schema": 1, "fingerprint": None}, {"schema": 1, "fingerprint": "XYZ"},
                   {"schema": 1, "fingerprint": 1234567890123456789012345678901234567890123456789012345678901234}, [1], "text", 7)
        for helper in WORKERS:
            owner = WORKERS[helper][1]
            entry = worker_entry(helper, "node", custom)
            for record in records:
                with self.subTest(helper=helper, record=record):
                    def setup(home, record=record, helper=helper, entry=entry, owner=owner):
                        self.worker_config(home, helper, {BRIDGE: entry})
                        value = {key: (fingerprint(entry) if item == "MATCH" else item) for key, item in record.items()} if isinstance(record, dict) else record
                        home.json(owner, value)
                    self.worker(setup, (helper, "remove"), (helper, "check", "--core"))
            with self.subTest(helper=helper, case="relative server with a matching record"):
                relative = worker_entry(helper, "node", "relative/tools/pi-subagent-bridge/src/server.ts")

                def setup_relative(home, helper=helper, relative=relative, owner=owner):
                    self.worker_config(home, helper, {BRIDGE: relative})
                    home.json(owner, {"schema": 1, "fingerprint": fingerprint(relative)})
                outcomes = self.worker(setup_relative, (helper, "remove"))
                self.assertEqual(outcomes[0][0], 1)

    def test_workers_unreadable_owner_records(self):
        custom = "/opt/custom/tools/pi-subagent-bridge/src/server.ts"
        for helper in WORKERS:
            owner = WORKERS[helper][1]
            entry = worker_entry(helper, "node", custom)

            def symlinked(home, helper=helper, entry=entry, owner=owner):
                self.worker_config(home, helper, {BRIDGE: entry})
                home.put("elsewhere.json", "{}")
                home.link(owner, f"{home.path}/elsewhere.json")

            def directory(home, helper=helper, entry=entry, owner=owner):
                self.worker_config(home, helper, {BRIDGE: entry})
                home.mkdir(owner)

            def dangling(home, owner=owner):
                home.link(owner, "missing.json")

            def malformed(home, owner=owner):
                home.put(owner, "{")

            def malformed_installed(home, helper=helper, owner=owner):
                home.put("bin/node", "#!/bin/sh\n", 0o755)
                self.worker_config(home, helper, {BRIDGE: worker_entry(helper, f"{home.path}/bin/node", home.server)})
                home.put(owner, "nope")

            for setup in (symlinked, directory, dangling, malformed, malformed_installed):
                with self.subTest(helper=helper, setup=setup.__name__):
                    self.worker(setup, (helper, "check", "--core"), (helper, "install", "--core"), (helper, "remove"), (helper, "check", "--core"))

    def test_workers_reject_unreadable_or_misshapen_configurations(self):
        texts = ("", "   \n", "{", "[1, 2", "{'a': 1}", '{"a": 1,}', "nope", '{"a": 1} x', '{"a": 01}', '{"a": tru}', "[]", "3", "null", '"text"',
                 '{"mcpServers": []}', '{"mcpServers": null}', '{"mcpServers": "x"}', '{"mcpServers": 3}', '{"é": nul}')
        for helper in WORKERS:
            config = WORKERS[helper][0]
            for text in texts:
                with self.subTest(helper=helper, text=text):
                    outcomes = self.worker(lambda home, text=text, config=config: home.put(config, text),
                                           (helper, "check", "--core"), (helper, "install", "--core"), (helper, "remove"), (helper, "plan"))
                    self.assertEqual([item[0] for item in outcomes], [1, 1, 1, 1])
            with self.subTest(helper=helper, case="directory"):
                self.worker(lambda home, config=config: home.mkdir(config), (helper, "install", "--core"), (helper, "remove"))
            with self.subTest(helper=helper, case="symlink"):
                def symlinked(home, config=config):
                    home.put("elsewhere.json", "{}")
                    home.link(config, f"{home.path}/elsewhere.json")
                outcomes = self.worker(symlinked, (helper, "install", "--core"), (helper, "check", "--core"), (helper, "remove"))
                self.assertEqual([item[0] for item in outcomes], [1, 1, 1])
            with self.subTest(helper=helper, case="byte order mark"):
                self.worker(lambda home, config=config: home.put(config, "﻿" + json.dumps({"keep": 1}, indent=2) + "\n"),
                            (helper, "install", "--core"), (helper, "check", "--core"), (helper, "remove"))
            with self.subTest(helper=helper, case="absent"):
                outcomes = self.worker(lambda home: None, (helper, "remove"), (helper, "check", "--core"))
                self.assertEqual([item[0] for item in outcomes], [0, 1])

    def test_workers_rewrite_configurations_like_python(self):
        for helper in WORKERS:
            config = WORKERS[helper][0]
            documents = (
                '{"theme":"dark","mcpServers":{"keep":{"command":"keep","args":["é","\\u00e9","\\ud83d\\ude00"]}},"z":[1,2.50,1e3]}\n',
                '{"mcpServers": {"keep": {}}, "mcpServers": {"other": 1}}',
                '{"a": 1}', '{}', '{"mcpServers": {}}', '{"z": {"y": [true, false, null]}, "mcpServers": {"b": 1, "a": 2}}\n',
                '{\n    "mcpServers": {\n        "keep": {"command": "k"}\n    }\n}\n',
            )
            for text in documents:
                for mode in (0o600, 0o640, 0o644):
                    with self.subTest(helper=helper, text=text, mode=oct(mode)):
                        def setup(home, text=text, mode=mode, config=config):
                            home.put("bin/node", "#!/bin/sh\n", 0o755)
                            home.put(config, text, mode)
                        outcomes = self.worker(setup, (helper, "install", "--core"), (helper, "install", "--core"), (helper, "remove"), (helper, "remove"))
                        self.assertEqual([item[0] for item in outcomes], [0, 0, 0, 0])

    def test_workers_resolve_node_like_python(self):
        for helper in WORKERS:
            def managed(home):
                home.put(".local/share/nodejs/current/bin/node", "#!/bin/sh\n", 0o755)
                home.put("bin/node", "#!/bin/sh\n", 0o755)

            def managed_not_executable(home):
                home.put(".local/share/nodejs/current/bin/node", "#!/bin/sh\n", 0o644)
                home.put("bin/node", "#!/bin/sh\n", 0o755)

            def managed_directory(home):
                home.mkdir(".local/share/nodejs/current/bin/node")
                home.put("bin/node", "#!/bin/sh\n", 0o755)

            def path_only(home):
                home.put("bin/node", "#!/bin/sh\n", 0o755)

            def outdated(home, helper=helper):
                path_only(home)
                self.worker_config(home, helper, {BRIDGE: worker_entry(helper, "/old/bin/node", home.server)})

            def current(home, helper=helper):
                path_only(home)
                self.worker_config(home, helper, {BRIDGE: worker_entry(helper, f"{home.path}/bin/node", home.server)})
                home.json(WORKERS[helper][1], {"schema": 1, "fingerprint": fingerprint(worker_entry(helper, f"{home.path}/bin/node", home.server))})

            for setup in (managed, managed_not_executable, managed_directory, path_only, outdated, current):
                with self.subTest(helper=helper, setup=setup.__name__):
                    self.worker(setup, (helper, "plan", "--core"), (helper, "check", "--core"), (helper, "install", "--core"),
                                (helper, "check", "--core"), (helper, "plan", "--core"))

    def test_workers_link_only_layouts_they_own(self):
        def real_modules(home, versions=None, pnpm=False, muse="0.1.0"):
            install_runtime(home)
            versions = versions or {"@earendil-works/pi-coding-agent": "1.8.0", "pi-subagents": "0.87.0"}
            if muse:
                versions = {**versions, "pi-muse-subscription": muse}
            for name, version in versions.items():
                target = home.project / "node_modules" / name / "package.json"
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(json.dumps({"version": version}))
            if pnpm:
                (home.project / "node_modules/.pnpm").mkdir()

        def legacy_runtime(home):
            home.put(".local/share/pi/.usr-pi-runtime.json", "{}")
            home.put(".local/share/pi/bin/pi", "#!/bin/sh\n")

        def setups():
            yield "real modules", lambda home: real_modules(home)
            yield "no muse", lambda home: real_modules(home, muse=None)
            yield "old muse", lambda home: real_modules(home, muse="0.0.1")
            yield "old sdk", lambda home: real_modules(home, {"@earendil-works/pi-coding-agent": "1.7.0", "pi-subagents": "0.87.0"})
            yield "no subagents", lambda home: real_modules(home, {"@earendil-works/pi-coding-agent": "1.8.0"})
            yield "pnpm", lambda home: real_modules(home, pnpm=True)

            def bad_manifest(home):
                real_modules(home)
                (home.project / "node_modules/pi-subagents/package.json").write_text("{")
            yield "bad manifest", bad_manifest

            def list_manifest(home):
                real_modules(home)
                (home.project / "node_modules/pi-subagents/package.json").write_text("[]")
            yield "list manifest", list_manifest

            def numeric_version(home):
                real_modules(home)
                (home.project / "node_modules/pi-muse-subscription/package.json").write_text('{"version": 1}')
            yield "numeric version", numeric_version

            def current_link(home):
                install_runtime(home)
                (home.project / "node_modules").symlink_to(f"{home.path}/.local/share/pi-runtime/current/node_modules")
            yield "current link", current_link

            def legacy_link(home):
                install_runtime(home)
                legacy_runtime(home)
                (home.project / "node_modules").symlink_to(f"{home.path}/.local/share/pi/node_modules")
            yield "legacy link", legacy_link

            def legacy_link_unstamped(home):
                install_runtime(home)
                home.put(".local/share/pi/bin/pi", "#!/bin/sh\n")
                (home.project / "node_modules").symlink_to(f"{home.path}/.local/share/pi/node_modules")
            yield "legacy link without stamp", legacy_link_unstamped

            def foreign_link(home):
                install_runtime(home)
                (home.project / "node_modules").symlink_to("/elsewhere/node_modules")
            yield "foreign link", foreign_link

            def dangling_link(home):
                install_runtime(home)
                (home.project / "node_modules").symlink_to("missing")
            yield "dangling link", dangling_link

            def file_modules(home):
                install_runtime(home)
                (home.project / "node_modules").write_text("x")
            yield "file", file_modules

            def empty_modules(home):
                install_runtime(home)
                (home.project / "node_modules").mkdir()
            yield "empty directory", empty_modules

        for helper in WORKERS:
            for label, setup in setups():
                with self.subTest(helper=helper, case=label):
                    def prepared(home, setup=setup, helper=helper):
                        home.put("bin/node", "#!/bin/sh\n", 0o755)
                        setup(home)
                    self.worker(prepared, (helper, "check"), (helper, "plan"), (helper, "install"), (helper, "check"), (helper, "install"))

    def test_workers_judge_the_selected_runtime_like_python(self):
        def pin(**changes):
            return lambda document: document.update(changes)

        def target_entry(**changes):
            def change(document):
                key, _ = host_platform()
                document["targets"][key].update(changes)
            return change

        def receipt(**changes):
            return lambda document: document.update(changes)

        cases: dict[str, RuntimeChange] = {
            "valid": {}, "bad pointer": {"pointer": "releases/xyz"}, "absolute pointer": {"pointer": "/tmp/x"},
            "other sha": {"pointer": "releases/" + "c" * 64},
            "schema": {"pin_change": pin(schema=2)}, "bool schema": {"pin_change": pin(schema=True)}, "profile": {"pin_change": pin(profile="x")},
            "version": {"pin_change": pin(version="1.8")}, "revision": {"pin_change": pin(builder_revision="zz")},
            "provenance": {"pin_change": pin(provenance_sha256="zz")}, "url scheme": {"pin_change": pin(release_url="ftp://x/")},
            "url query": {"pin_change": pin(release_url="https://x/?a=1")}, "no url": {"pin_change": pin(release_url=3)},
            "http remote": {"pin_change": pin(release_url="http://pi.example.test/")}, "http loopback": {"pin_change": pin(release_url="http://127.0.0.1:8/")},
            "archive": {"pin_change": target_entry(archive="x.tar.xz")}, "bytes": {"pin_change": target_entry(bytes=0)},
            "bool bytes": {"pin_change": target_entry(bytes=True)}, "digest": {"pin_change": target_entry(sha256="B" * 64)},
            "target": {"receipt_change": receipt(target="other")}, "no target": {"receipt_change": lambda document: document.pop("target")},
            "no pin": {"receipt_change": lambda document: document.pop("pin")}, "pin list": {"receipt_change": receipt(pin=[])},
        }
        for helper in WORKERS:
            for label, options in cases.items():
                with self.subTest(helper=helper, case=label):
                    def setup(home, options=options):
                        home.put("bin/node", "#!/bin/sh\n", 0o755)
                        install_runtime(home, pin_change=options.get("pin_change"), receipt_change=options.get("receipt_change"),
                                        pointer=options.get("pointer"))
                    self.worker(setup, (helper, "install", "--core"), (helper, "check"), (helper, "plan"), (helper, "install"), (helper, "check"))

    def test_workers_require_the_selection_to_name_the_pinned_generation(self):
        for helper in WORKERS:
            def setup(home):
                home.put("bin/node", "#!/bin/sh\n", 0o755)
                sha = install_runtime(home)
                releases = home.path / ".local/share/pi-runtime/releases"
                (releases / sha).rename(releases / ("c" * 64))
                current = home.path / ".local/share/pi-runtime/current"
                current.unlink()
                current.symlink_to("releases/" + "c" * 64)
            outcomes = self.worker(setup, (helper, "install", "--core"), (helper, "check"), (helper, "install"))
            self.assertEqual([item[0] for item in outcomes], [0, 1, 1])

    def test_workers_judge_runtime_files_and_links_like_python(self):
        sha = "b" * 64

        def receipt_file(home: Home) -> Path:
            return home.path / f".local/share/pi-runtime/releases/{sha}/.usr-pi-release.json"

        def base(home):
            home.put("bin/node", "#!/bin/sh\n", 0o755)
            install_runtime(home)

        def no_receipt(home):
            base(home)
            receipt_file(home).unlink()

        def receipt_text(text: str):
            def setup(home):
                base(home)
                receipt_file(home).write_text(text)
            return setup

        def receipt_link(home):
            base(home)
            real = receipt_file(home)
            real.rename(real.with_name("moved.json"))
            real.symlink_to("moved.json")

        def release_link(home):
            base(home)
            release = home.path / f".local/share/pi-runtime/releases/{sha}"
            release.rename(release.with_name("moved"))
            release.symlink_to("moved")

        def releases_link(home):
            base(home)
            releases = home.path / ".local/share/pi-runtime/releases"
            releases.rename(releases.with_name("moved"))
            releases.symlink_to("moved")

        def prefix_link(home):
            base(home)
            prefix = home.path / ".local/share/pi-runtime"
            prefix.rename(prefix.with_name("moved"))
            prefix.symlink_to("moved")

        def current_directory(home):
            base(home)
            current = home.path / ".local/share/pi-runtime/current"
            current.unlink()
            current.mkdir()

        def receipt_directory(home):
            base(home)
            real = receipt_file(home)
            real.unlink()
            real.mkdir()

        setups = {"valid": base, "no receipt": no_receipt, "receipt syntax": receipt_text("{"), "receipt list": receipt_text("[]"),
                  "receipt null": receipt_text("null"), "receipt link": receipt_link, "release link": release_link,
                  "releases link": releases_link, "prefix link": prefix_link, "current directory": current_directory,
                  "receipt directory": receipt_directory}
        for helper in WORKERS:
            for label, setup in setups.items():
                with self.subTest(helper=helper, case=label):
                    self.worker(setup, (helper, "install", "--core"), (helper, "check"), (helper, "install"), (helper, "check"))

    def test_workers_honor_the_data_home(self):
        for helper in WORKERS:
            def setup(home):
                home.put("bin/node", "#!/bin/sh\n", 0o755)
                install_runtime(home, data="custom/data")
            steps = [(helper, action) for action in ("check", "install", "check", "plan")]
            with self.subTest(helper=helper, case="absolute"):
                outcomes = self.worker(setup, *steps, env={"XDG_DATA_HOME": "<HOME>/custom/data"})
                self.assertEqual([item[0] for item in outcomes], [1, 0, 0, 0])
            for value in ("relative/data", "."):
                with self.subTest(helper=helper, case=value):
                    outcomes = self.worker(setup, *steps, (helper, "install", "--core"), (helper, "check", "--core"), env={"XDG_DATA_HOME": value})
                    self.assertIn("XDG_DATA_HOME must be absolute", outcomes[1][2])
                    self.assertEqual(outcomes[-1][0], 0)

    def test_workers_report_usage_like_python(self):
        for helper in WORKERS:
            usage = f"usage: {helper}-worker.py {{plan|check|install|remove}} [--core]"
            for steps in (((helper,),), ((helper, "check", "--core", "extra"),), ((helper, "check", "--cor"),), ((helper, "frob"),),
                          ((helper, "frob", "--core"),)):
                with self.subTest(helper=helper, steps=steps):
                    outcomes = self.worker(lambda home: None, *steps)
                    self.assertEqual(outcomes[0][0], 1)
                    self.assertIn(usage, outcomes[0][2])
            with self.subTest(helper=helper, case="unknown action while disabled"):
                outcomes = self.worker(lambda home: None, (helper, "frob"), on=False)
                self.assertEqual(outcomes[0][0], 1)
                self.assertIn(usage, outcomes[0][2])
            with self.subTest(helper=helper, case="unknown action behind a bad configuration"):
                outcomes = self.worker(lambda home, helper=helper: home.put(WORKERS[helper][0], "{"), (helper, "frob"))
                self.assertNotIn("usage", outcomes[0][2])

    @unittest.skipIf(xsh_prepared.recording(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self) -> None:
        source = xsh_prepared.FIXTURES / self.fixture.module / "BridgeTests.test_opencode_absent_configuration_is_a_noop.json"
        recorded = source.read_text()
        corrupted = recorded.replace('"exit": 0', '"exit": 99', 1)
        self.assertNotEqual(recorded, corrupted)
        directory = self.root / "corrupted"
        directory.mkdir()
        path = directory / self.fixture.path.name

        def replay(text: str) -> None:
            path.write_text(text)
            self.fixture = xsh_prepared.Fixture(self, self.root, directory)
            self.opencode_remove_and_verify(lambda home: None)

        replay(recorded)
        with self.assertRaisesRegex(self.failureException, "observation 1 of"):
            replay(corrupted)


if __name__ == "__main__":
    unittest.main()
