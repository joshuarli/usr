"""`sync hosts` and `sync COMMAND --all` through the public launcher on the XSH executor, replayed against fixtures recorded
from the Python executor.

Each run uses a scratch checkout, a fake `ssh` that answers by host name, a fake `tailscale`, and a policy file under
the scratch root; nothing contacts a real host.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import test_integration  # noqa: E402
import xsh_prepared  # noqa: E402

XSH = test_integration.XSH
XSH_BUILDLIB = test_integration.XSH_BUILDLIB
PLAN_STATES = ("conflict", "apply", "check", "current", "login", "warn")
APPLY_STATES = ("failed", "blocked", "applied", "current", "tolerated", "login")

FAKE_SSH = """#!/bin/sh
[ "$#" -eq 6 ] && [ "$1" = -o ] && [ "$2" = BatchMode=yes ] && [ "$3" = -o ] && [ "$4" = ConnectTimeout=8 ] || { echo "fake ssh: unexpected arguments" >&2; exit 97; }
name=$5
case "$6" in
  *"git fetch"*) kind=repo; case "$6" in *"merge --ff-only"*) [ ! -f "$FLEET_FAKE/$name.pull.out" ] || kind=pull ;; esac ;;
  *"sh sync "*) kind=sync ;;
  *) kind=other ;;
esac
printf '%s\\n' "$@" > "$FLEET_FAKE/log/$name.$kind.argv"
if [ -f "$FLEET_FAKE/$name.$kind.after" ]; then
  waited=0
  until grep -qF "$(cat "$FLEET_FAKE/$name.$kind.after")" "$FLEET_FAKE/stderr"; do
    [ "$waited" -lt 600 ] || { echo "fake ssh: $name never saw $(cat "$FLEET_FAKE/$name.$kind.after")" >&2; exit 96; }
    sleep 0.05
    waited=$((waited + 1))
  done
fi
[ ! -f "$FLEET_FAKE/$name.$kind.sleep" ] || exec sleep "$(cat "$FLEET_FAKE/$name.$kind.sleep")"
[ ! -f "$FLEET_FAKE/$name.$kind.out" ] || cat "$FLEET_FAKE/$name.$kind.out"
[ ! -f "$FLEET_FAKE/$name.$kind.err" ] || cat "$FLEET_FAKE/$name.$kind.err" >&2
code=0
[ ! -f "$FLEET_FAKE/$name.$kind.code" ] || code=$(cat "$FLEET_FAKE/$name.$kind.code")
exit "$code"
"""

FAKE_TAILSCALE = """#!/bin/sh
[ "$1" = ip ] || exit 3
cat "$FLEET_FAKE/tailscale.ips" 2>/dev/null
exit 0
"""

STUB_SYNC = """#!/bin/sh
printf '%s\\n' "$@" > "$FLEET_FAKE/log/local.sync.argv"
cat "$FLEET_FAKE/local.sync.out"
exit 0
"""

POLICY = """{
  // the usr machines
  "hosts": {
    "work": "100.0.0.1",
    "ok": "100.0.0.2",
    "busy": "100.0.0.3",
    "conflict": "100.0.0.4",
    "down": "100.0.0.5",
    "gone": "100.0.0.6",
    "nojson": "100.0.0.7",
    "doc": "100.0.0.8",
    "multi": "100.0.0.9",
    "badschema": "100.0.0.10",
    "broken": "100.0.0.11",
    "blocked": "100.0.0.12",
    "fetchfail": "100.0.0.13",
    "diverged": "100.0.0.14",
    "feature": "100.0.0.15",
    "failcode": "100.0.0.16",
    "empty": "100.0.0.17",
    "ahead": "100.0.0.18",
    "longerr": "100.0.0.19",
    "silent": "100.0.0.20",
    "partial": "100.0.0.21",
    "weird": "100.0.0.22",
  },
  "acls": [],
}
"""
REMOTE = [line.split('"')[1] for line in POLICY.splitlines() if line.startswith('    "')]
REPO_OK = "before=abc1234\nbranch=main\ndirty=0\nbehind=0\nahead=0\n"
PULLED = "before=abc1234\nbranch=main\ndirty=0\nbehind=1\nahead=0\npull=updated\nafter=def5678\n"
GIT_ENV = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}


def report(command: str, *tasks: tuple[str, str, str]) -> str:
    states = APPLY_STATES if command == "apply" else PLAN_STATES
    tally = dict.fromkeys(states, 0)
    for _, state, _ in tasks:
        tally[state] = tally.get(state, 0) + 1
    return json.dumps({"schema": 1, "command": command, "host": "x",
                       "tasks": [{"name": name, "state": state, "detail": detail} for name, state, detail in tasks], "counts": tally}) + "\n"


CURRENT = (("links", "current", "links match"), ("tool:fd", "check", "installed"))


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class FleetFixture(test_integration.SyncFixture):
    """A scratch checkout whose policy, `ssh` and `tailscale` are fakes, run through the executor the fixture names."""

    maxDiff = None

    def setUp(self):
        super().setUp()
        for source in [SOURCE / "fleet.py", *SOURCE.glob("*.xsh")]:
            shutil.copy2(source, self.root / "tools/sync" / source.name)
        self._script("bin/uname", '#!/bin/sh\ncase "$1" in -m) echo x86_64 ;; *) echo Linux ;; esac\n')
        self._script("bootstrap/buildlib-run", f'#!/bin/sh\n[ -z "$SYNC_FD_XSH" ] || {{ echo python-attempted >&2; exit 99; }}\n'
                                               f'[ "$1" != -- ] || shift\nexec "{sys.executable}" "$@"\n')
        self._script("bin/ssh", FAKE_SSH)
        self._script("bin/tailscale", FAKE_TAILSCALE)
        self._script("hosts-sync", test_integration.SYNC_SHIM)
        self.fake = self.root / "fake"
        (self.fake / "log").mkdir(parents=True)
        (self.root / "tailscale").mkdir()
        self.policy = self.root / "tailscale/policy.json"
        self.policy.write_text(POLICY)
        self.env["FLEET_FAKE"] = str(self.fake)
        self.xsh_env = dict(self.env, SYNC_FD_XSH=XSH, SYNC_FD_XSH_ENTRY=str(Path(XSH_BUILDLIB) / "install.xsh"))
        self.tailscale("100.9.9.9\nfd7a::1\n")
        self.fixture = xsh_prepared.Fixture(self, self.root)
        self.known: dict[str, str] = {}
        shared = self.root / "home/.config/sh"
        shared.mkdir(parents=True)
        (shared / "config.sh").write_text("# fixture stub\n")

    def tailscale(self, text: str) -> None:
        (self.fake / "tailscale.ips").write_text(text)

    def behave(self, name: str, kind: str, out: str = "", err: str = "", code: int = 0, sleep: str = "", after: str = "") -> None:
        """Script one fake `ssh` answer; `after` holds it until the executor's stderr shows that text, failing after about 30 s."""
        for suffix, value in (("out", out), ("err", err), ("after", after)):
            if value:
                (self.fake / f"{name}.{kind}.{suffix}").write_text(value)
        if code:
            (self.fake / f"{name}.{kind}.code").write_text(str(code))
        if sleep:
            (self.fake / f"{name}.{kind}.sleep").write_text(sleep)

    def matrix(self) -> None:
        for name in ("work", "ok", "ahead", "feature", "diverged", "blocked", "fetchfail", "failcode", "empty", "gone", "partial", "weird"):
            self.behave(name, "sync", out=report("plan", *CURRENT))
        for name in ("work", "ok"):
            self.behave(name, "repo", out=REPO_OK)
            self.behave(name, "pull", out=PULLED)
        self.behave("busy", "repo", out=REPO_OK.replace("behind=0", "behind=2").replace("dirty=0", "dirty=1"))
        self.behave("busy", "sync", out="progress line\n" + report(
            "plan", ("links", "current", "links match"),
            ("tool:agent-browser", "apply", "missing agent-browser; LINK: a; LINK: b; CONFLICT: c"),
            ("auth:devin", "login", "not signed in"), ("pi", "check", "ok")))
        self.behave("conflict", "repo", out=REPO_OK)
        self.behave("conflict", "sync", out=report("plan", ("links", "conflict", "CONFLICT: .zshrc")), code=1)
        self.behave("down", "repo", err="ssh: connect to host down: Operation timed out\n", code=255)
        self.behave("gone", "repo", out="repo=missing\n")
        self.behave("nojson", "repo", out=REPO_OK)
        self.behave("nojson", "sync", out="not json\n", err="sync: no working Python\n", code=1)
        self.behave("doc", "repo", out=REPO_OK)
        self.behave("doc", "sync", out=report("doctor", ("links", "apply", "drift")), err="warn\nproblem: simulated legacy failure\n\n", code=1)
        self.behave("multi", "repo", out=REPO_OK)
        self.behave("multi", "sync", out=report("plan", ("links", "conflict", "CONFLICT: first")) + "progress\n" + report("plan", *CURRENT) + "done\n")
        self.behave("badschema", "repo", out=REPO_OK)
        self.behave("badschema", "sync", out=report("plan", *CURRENT) + '{"schema": 2, "tasks": []}\n', err="old sync\nlast stderr line\n")
        self.behave("broken", "repo", out=REPO_OK)
        self.behave("broken", "sync", out=report("plan", *CURRENT) + '{"schema": 1, "tasks": [\n', code=2)
        self.behave("blocked", "repo", out=REPO_OK.replace("behind=0", "behind=1").replace("dirty=0", "dirty=1"))
        self.behave("blocked", "pull", out=REPO_OK.replace("behind=0", "behind=1").replace("dirty=0", "dirty=1") + "pull=blocked\nafter=abc1234\n")
        self.behave("fetchfail", "repo", out="before=abc1234\nbranch=main\ndirty=0\nfetch=failed\n")
        self.behave("diverged", "repo", out=REPO_OK.replace("behind=0", "behind=1").replace("ahead=0", "ahead=3"))
        self.behave("feature", "repo", out=REPO_OK.replace("branch=main", "branch=feature"))
        self.behave("failcode", "repo", out=REPO_OK, code=3)
        self.behave("empty", "repo")
        self.behave("ahead", "repo", out=REPO_OK.replace("ahead=0", "ahead=2").replace("dirty=0", "dirty=3"))
        self.behave("longerr", "repo", out=REPO_OK)
        self.behave("longerr", "sync", err="first\n" + "x" * 200 + "é\n", code=1)
        self.behave("silent", "repo", out=REPO_OK)
        self.behave("silent", "sync", code=4)
        self.behave("partial", "repo", out=REPO_OK, err="ssh: connection reset\n", code=255)
        self.behave("weird", "repo", err="exec failed\n", code=1)

    def git(self, cwd: Path, *args: str) -> str:
        return subprocess.run(["git", "-C", str(cwd), *args], check=True, capture_output=True, text=True,
                              env={**self.env, **GIT_ENV}).stdout.strip()

    def lane(self, executor: str, *args: str, launcher: str = "hosts-sync", driver: list[str] | None = None):
        shutil.rmtree(self.fake / "log")
        (self.fake / "log").mkdir()
        env = self.xsh_env if executor == "xsh" else self.env
        argv = ["sh", str(self.root / launcher), *args]
        if driver is not None:
            env = dict(env, XSH_MODULE_PATH=f"{XSH_BUILDLIB}:{SOURCE}")
            argv = [XSH, str(SOURCE / "test_fleet_driver.xsh"), "--", str(self.root), *driver, *args] if executor == "xsh" else [
                sys.executable, "-s", "-c", PATCHED, str(self.root / "tools/sync"), *driver, *args]
        xsh_prepared.verify(env, self.root)
        progress = self.fake / "stderr"
        with progress.open("w") as stderr:
            result = subprocess.run(argv, env=env, text=True, stdout=subprocess.PIPE, stderr=stderr, timeout=120, cwd=self.root)
        result.stderr = progress.read_text()
        logs = {path.name: path.read_text() for path in sorted((self.fake / "log").iterdir())}
        self.assertNotIn("python-attempted", result.stderr)
        return result, logs

    def scrub(self, text: str) -> str:
        for sha, token in self.known.items():
            text = text.replace(sha, token).replace(sha[:7], token)
        return text

    def compare(self, *args: str, status: int | None = None, prepare=None, strict_order: bool = False, **options):
        if prepare is not None:
            prepare()
        result, logs = self.lane(self.fixture.executor, *args, **options)
        stderr = self.scrub(re.sub(r"done in \d+s", "done in Ns", result.stderr)).splitlines()
        self.fixture.check({"stdout": self.scrub(result.stdout), "exit": result.returncode,
                            "stderr": stderr if strict_order else {"first": stderr[:1], "rest": sorted(stderr[1:])},
                            "logs": {name: self.scrub(text) for name, text in logs.items()}})
        if status is not None:
            self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return result

    def hosts(self, *args: str, **options):
        return self.compare("hosts", *args, **options)


PATCHED = """
import sys
sys.path.insert(0, sys.argv[1])
import fleet
fleet.TIMEOUTS.update(pull=int(sys.argv[2]), plan=int(sys.argv[3]), doctor=int(sys.argv[3]), apply=int(sys.argv[3]))
sys.exit(fleet.main(sys.argv[4:]))
"""


class FleetReportTests(FleetFixture):
    def setUp(self):
        super().setUp()
        self.matrix()

    def test_plan_classifies_every_host(self):
        out = self.hosts("plan", status=1).stdout
        self.assertRegex(out, r"(?m)^  down +- +unreachable$")
        self.assertRegex(out, r"(?m)^  gone +- +no ~/usr +skipped$")
        self.assertRegex(out, r"(?m)^  nojson +abc1234 +up to date +sync plan: sync: no working Python$")
        self.assertRegex(out, r"(?m)^  busy +abc1234 +2 behind, 1 local change +✓ 1 to apply · 1 signed out · 2 up to date$")
        self.assertIn("1 conflict", out)
        self.assertIn("\nbusy\n  apply     tool:agent-browser  3 changes\n", out)
        self.assertIn("sync plan: sync: no working Python", out)
        self.assertRegex(out, r"(?m)^  multi +abc1234 +up to date +✓ 2 up to date$")
        self.assertRegex(out, r"(?m)^  badschema +abc1234 +up to date +sync plan: last stderr line$")
        self.assertRegex(out, r"(?m)^  broken +abc1234 +up to date +sync plan: ")
        self.assertRegex(out, r"(?m)^  longerr +abc1234 +up to date +sync plan: x{160}$")
        self.assertRegex(out, r"(?m)^  silent +abc1234 +up to date +sync plan: exit 4$")
        self.assertRegex(out, r"(?m)^  partial +abc1234 +up to date +✓ 2 up to date$")
        self.assertRegex(out, r"(?m)^  weird +- +on None, not main +✓ 2 up to date$")
        self.assertRegex(out, r"(?m)^  ahead +abc1234 +2 unpushed, 3 local changes ")

    def test_default_command_is_plan_and_show_all_lists_quiet_tasks(self):
        plain = self.hosts(status=1).stdout
        self.assertTrue(plain.startswith("sync hosts plan\n"))
        shown = self.hosts("--show-all", "plan", status=1).stdout
        self.assertIn("\nok\n  current   links    links match\n  check     tool:fd  installed\n", shown)
        self.assertNotIn("\nok\n", plain)

    def test_doctor_counts_pending_work_as_failure(self):
        out = self.hosts("doctor", status=1).stdout
        self.assertRegex(out, r"(?m)^  doc +abc1234 +up to date +sync doctor: problem: simulated legacy failure$")
        self.assertRegex(out, r"(?m)^  busy .*✗ 1 to apply")

    def test_pull_reports_the_checkout_only(self):
        out = self.hosts("pull", status=1).stdout
        self.assertRegex(out, r"(?m)^  ok +def5678 +updated abc1234→def5678$")
        self.assertRegex(out, r"(?m)^  blocked +abc1234 +pull blocked by local changes, 1 local change$")
        self.assertRegex(out, r"(?m)^  fetchfail +abc1234 +fetch failed$")
        self.assertRegex(out, r"(?m)^  diverged +abc1234 +diverged \(3 ahead, 1 behind\)$")
        self.assertRegex(out, r"(?m)^  feature +abc1234 +on feature, not main$")
        self.assertFalse(any(name.endswith(".sync.argv") for name in self.lane(self.fixture.executor, "hosts", "pull")[1]))

    def test_apply_syncs_only_hosts_whose_checkout_is_usable(self):
        _, logs = self.lane(self.fixture.executor, "hosts", "apply")
        syncs = sorted(name.split(".")[0] for name in logs if name.endswith(".sync.argv"))
        self.assertEqual(syncs, sorted(["work", "ok", "busy", "conflict", "nojson", "doc", "multi", "badschema", "broken", "ahead", "longerr", "silent"]))
        out = self.hosts("apply", status=1).stdout
        self.assertRegex(out, r"(?m)^  failcode +- +repository update failed \(exit 3\)$")
        self.assertRegex(out, r"(?m)^  empty +- +repository update check produced no output$")
        self.assertRegex(out, r"(?m)^  partial +- +repository update failed \(exit 255\)$")
        self.assertRegex(out, r"(?m)^  weird +- +repository update failed \(exit 1\)$")
        self.assertRegex(out, r"(?m)^  blocked +abc1234 +pull blocked by local changes, 1 local change +skipped$")
        self.assertRegex(out, r"(?m)^  ok +def5678 +updated abc1234→def5678 +✓ ")
        self.assertIn("sync apply", out)

    def test_host_filter_keeps_policy_order_and_unknown_hosts_fail(self):
        out = self.hosts("plan", "doc", "ok", status=1).stdout
        self.assertLess(out.index("\n  ok "), out.index("\n  doc "))
        self.assertNotIn("busy", out)
        self.assertEqual(self.hosts("plan", "ok", "ok", status=0).stdout, self.hosts("plan", "ok", status=0).stdout)
        unknown = self.hosts("plan", "ok", "nope", "nada", status=1)
        self.assertEqual(unknown.stderr, "sync: not in the tailnet policy hosts: nope, nada\n")
        self.assertEqual(unknown.stdout, "")

    def test_hosts_argument_errors(self):
        usage = "sync: usage: sync hosts [pull|plan|doctor|apply] [HOST...] [--all] [--show-all]\n"
        for argv in (["plan", "--bogus"], ["--json"], ["plan", "--json"], ["-x", "ok"]):
            self.assertEqual(self.hosts(*argv, status=1).stderr, usage)
        for argv in (["--all", "ok"], ["plan", "--all", "ok"], ["apply", "ok", "--all"]):
            self.assertEqual(self.hosts(*argv, status=1).stderr, "sync: hosts: use either --all or host names, not both\n")
        self.assertEqual(self.hosts("--all", "--show-all", status=1).stdout, self.hosts("plan", "--show-all", status=1).stdout)

    def test_all_maps_to_the_fleet_command(self):
        for command in ("plan", "doctor", "apply"):
            mapped = self.compare(command, "--all", status=1)
            self.assertEqual(mapped.stdout, self.hosts(command, status=1).stdout)
            shown = self.compare(command, "--all", "--show-all", status=1)
            self.assertEqual(shown.stdout, self.hosts(command, "--show-all", status=1).stdout)
            self.assertTrue(mapped.stdout.startswith(f"sync hosts {command}\n"))

    def test_all_refusals(self):
        refusals = {
            ("--all",): "sync: --all needs a command; use 'sh sync apply --all' to sync every machine\n",
            ("--all", "--json"): "sync: --all needs a command; use 'sh sync apply --all' to sync every machine\n",
            ("plan", "--all", "--json"): "sync: --all --json: a fleet run has no JSON output; use 'sh sync plan --json' for this machine\n",
            ("--json", "doctor", "--all"): "sync: --json --all: --all selects all machines; use 'sh sync hosts apply' to sync every machine\n",
            ("plan", "--all", "ok"): "sync: plan --all: unexpected argument 'ok'; use 'sh sync hosts plan HOST' to select machines\n",
            ("doctor", "--show-all", "--all", "--x"): "sync: doctor --all: unexpected argument '--x'; use 'sh sync hosts doctor HOST' to select machines\n",
            ("links", "--all"): "sync: links --all: --all selects all machines; use 'sh sync hosts apply' to sync every machine\n",
            ("check", "--all"): "sync: check --all: --all selects all machines; use 'sh sync hosts apply' to sync every machine\n",
            ("tools", "fd", "--all"): "sync: tools --all: --all selects all machines; use 'sh sync hosts apply' to sync every machine\n",
            ("nonsense", "--all", "--json"): "sync: nonsense --all: --all selects all machines; use 'sh sync hosts apply' to sync every machine\n",
        }
        for argv, message in refusals.items():
            found = self.compare(*argv, status=1)
            self.assertEqual(found.stdout, "")
            self.assertEqual(found.stderr, message)

    def test_stderr_lists_hosts_in_completion_order(self):
        self.behave("down", "repo", after=" busy done in ")
        self.behave("ok", "repo", after=" down done in ")
        found = self.hosts("plan", "ok", "busy", "down", status=1, strict_order=True)
        self.assertEqual([line.split()[1] for line in found.stderr.splitlines()[1:]], ["busy", "down", "ok"])
        self.assertEqual(found.stderr.splitlines()[0], "sync hosts plan: ok busy down")


class FleetPolicyTests(FleetFixture):
    def test_policy_comments_trailing_commas_and_order(self):
        for name in REMOTE:
            self.behave(name, "repo", out=REPO_OK)
            self.behave(name, "sync", out=report("plan", *CURRENT))
        out = self.hosts("plan", status=0).stdout
        names = [line.split()[0].rstrip("*") for line in out.splitlines()[2:2 + len(REMOTE)]]
        self.assertEqual(names, REMOTE)

    def test_policy_failures(self):
        self.policy.write_text('{"hosts": {}}')
        self.assertEqual(self.hosts("plan", status=1).stderr, "sync: tailscale/policy.json has no hosts map; add the usr machines there\n")
        self.policy.write_text('{"acls": []}')
        self.assertIn("has no hosts map", self.hosts("plan", status=1).stderr)
        self.policy.write_text('{"hosts": ["a"]}')
        self.assertIn("has no hosts map", self.hosts("plan", status=1).stderr)
        self.policy.write_text("{")
        self.assertTrue(self.hosts("plan", status=1).stderr.startswith("sync: Expecting property name"))
        self.policy.unlink()
        self.assertIn("[Errno 2] No such file or directory", self.hosts("plan", status=1).stderr)

    def test_duplicate_host_keys_keep_the_first_position_and_last_ip(self):
        self.policy.write_text('{"hosts": {"b": "100.0.0.2", "a": "100.0.0.1", "b": "100.0.0.9"}}')
        for name in ("a", "b"):
            self.behave(name, "repo", out=REPO_OK)
            self.behave(name, "sync", out=report("plan", *CURRENT))
        self.tailscale("100.0.0.2\n")
        found = self.hosts("plan", status=0)
        self.assertNotIn("this machine", found.stdout)
        self.assertLess(found.stdout.index("\n  b "), found.stdout.index("\n  a "))
        self.assertEqual(self.lane(self.fixture.executor, "hosts", "plan", "b")[1]["b.repo.argv"].splitlines()[4], "b")

    def test_a_missing_tailscale_leaves_every_host_remote(self):
        (self.root / "bin/tailscale").unlink()
        entries = []
        for index, entry in enumerate(filter(None, self.env["PATH"].split(os.pathsep))):
            if (Path(entry) / "tailscale").exists():
                mirror = self.root / f"path-{index}"
                mirror.mkdir()
                for program in Path(entry).iterdir():
                    if program.name != "tailscale":
                        (mirror / program.name).symlink_to(program)
                entry = str(mirror)
            entries.append(entry)
        search = os.pathsep.join(entries)
        self.assertIsNone(shutil.which("tailscale", path=search))
        self.env["PATH"] = self.xsh_env["PATH"] = search
        for name in ("work", "ok"):
            self.behave(name, "repo", out=REPO_OK)
            self.behave(name, "sync", out=report("plan", *CURRENT))
        self.policy.write_text('{"hosts": {"work": "100.0.0.1", "ok": "100.0.0.2"}}')
        found = self.hosts("plan", status=0)
        self.assertNotIn("this machine", found.stdout)


class FleetLocalHostTests(FleetFixture):
    """The host whose tailnet IP `tailscale ip` reports runs `sh -c` in the checkout; other hosts go through ssh."""

    def setUp(self):
        super().setUp()
        self.side = Path(tempfile.mkdtemp(dir=os.environ.get("TMPDIR") or None))
        self.addCleanup(shutil.rmtree, self.side, True)
        self.policy.write_text('{"hosts": {"work": "100.0.0.1", "ok": "100.0.0.2"}}')
        self.tailscale("100.0.0.1\nfd7a::1\n")
        self.behave("ok", "repo", out=REPO_OK)
        self.behave("ok", "sync", out=report("plan", *CURRENT))
        self._script("sync", STUB_SYNC)
        (self.fake / "local.sync.out").write_text(report("plan", ("links", "current", "links match"), ("tool:fd", "apply", "missing fd")))
        (self.root / ".gitignore").write_text("fake/\n__pycache__/\ntmp/\n")
        origin = self.side / "origin.git"
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], check=True, capture_output=True, env={**self.env, **GIT_ENV})
        self.git(self.root, "init", "-q", "-b", "main")
        (self.root / "note.txt").write_text("base\n")
        self.git(self.root, "add", ".")
        self.git(self.root, "commit", "-q", "-m", "base")
        self.git(self.root, "remote", "add", "origin", str(origin))
        self.git(self.root, "push", "-q", "-u", "origin", "main")
        self.base = self.git(self.root, "rev-parse", "HEAD")
        self.known[self.base] = "<BASE>"
        seed = self.side / "seed"
        self.git(self.side, "clone", "-q", str(origin), str(seed))
        (seed / "note.txt").write_text("advanced\n")
        self.git(seed, "commit", "-qam", "advance")
        self.git(seed, "push", "-q", "origin", "main")
        self.known[self.git(seed, "rev-parse", "HEAD")] = "<ADVANCED>"

    def reset(self, dirty: bool = False):
        def prepare():
            self.git(self.root, "reset", "-q", "--hard", self.base)
            if dirty:
                (self.root / "note.txt").write_text("local edit\n")
        return prepare

    def test_local_host_plan_runs_in_the_checkout(self):
        found = self.hosts("plan", prepare=self.reset(), status=0)
        self.assertRegex(found.stdout, r"(?m)^  work\* +[0-9a-f]{7} +1 behind +✓ 1 to apply · 1 up to date$")
        self.assertIn("\n  * this machine\n", found.stdout)
        _, logs = self.lane(self.fixture.executor, "hosts", "plan")
        self.assertEqual(logs["local.sync.argv"], "plan\n--json\n")
        self.assertNotIn("work.repo.argv", logs)
        self.assertIn("ok.repo.argv", logs)

    def test_local_apply_fast_forwards_then_syncs(self):
        found = self.hosts("apply", prepare=self.reset(), status=0)
        self.assertRegex(found.stdout, r"(?m)^  work\* +[0-9a-f]{7} +updated [0-9a-f]{7}→[0-9a-f]{7} ")
        self.assertEqual(self.git(self.root, "rev-parse", "--short=7", "HEAD"), self.git(self.root, "rev-parse", "--short=7", "origin/main"))

    def test_local_blocked_pull_never_applies(self):
        found = self.hosts("apply", prepare=self.reset(dirty=True), status=1)
        self.assertIn("pull blocked by local changes", found.stdout)
        self.assertNotIn("local.sync.argv", self.lane(self.fixture.executor, "hosts", "apply")[1])

    def test_pull_and_doctor_on_the_local_host(self):
        self.hosts("pull", prepare=self.reset(), status=0)
        self.hosts("doctor", prepare=self.reset(), status=1)


class FleetTimeoutTests(FleetFixture):
    """Short limits observe the timeout classes; the Python lane patches `fleet.TIMEOUTS`, the XSH lane passes the limits in."""

    def setUp(self):
        super().setUp()
        self.policy.write_text('{"hosts": {"slow": "100.0.0.1", "late": "100.0.0.2", "ok": "100.0.0.3"}}')
        self.tailscale("")
        self.behave("slow", "repo", sleep="5")
        self.behave("late", "repo", out=REPO_OK)
        self.behave("late", "sync", sleep="5")
        self.behave("ok", "repo", out=REPO_OK)
        self.behave("ok", "sync", out=report("plan", *CURRENT))

    def test_timeouts_classify(self):
        found = self.compare("plan", status=1, driver=["1", "1"])
        self.assertRegex(found.stdout, r"(?m)^  slow +- +timed out$")
        self.assertRegex(found.stdout, r"(?m)^  late +abc1234 +up to date +sync plan timed out$")
        self.assertRegex(found.stdout, r"(?m)^  ok +abc1234 +up to date +✓ ")


class FleetReplayTests(FleetFixture):
    def setUp(self):
        super().setUp()
        self.matrix()

    @unittest.skipIf(xsh_prepared.recording(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        source = xsh_prepared.FIXTURES / self.fixture.module / "FleetReportTests.test_default_command_is_plan_and_show_all_lists_quiet_tasks.json"
        recorded = json.loads(source.read_text())[0]
        directory = self.root / "corrupted"
        directory.mkdir()

        def replays(observation):
            (directory / self.fixture.path.name).write_text(json.dumps([observation]))
            self.fixture = xsh_prepared.Fixture(self, self.root, directory)
            self.hosts(status=1)

        replays(recorded)
        entry = next(iter(recorded["logs"]))
        for corrupted in ({**recorded, "stdout": recorded["stdout"] + "x"}, {**recorded, "exit": 0},
                          {**recorded, "stderr": {**recorded["stderr"], "rest": recorded["stderr"]["rest"][1:]}},
                          {**recorded, "logs": {**recorded["logs"], entry: recorded["logs"][entry] + "x"}},
                          {**recorded, "logs": {name: text for name, text in recorded["logs"].items() if name != entry}}):
            with self.assertRaises(self.failureException):
                replays(corrupted)


if __name__ == "__main__":
    unittest.main()
