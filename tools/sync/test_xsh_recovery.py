"""Kill the real sync process at fixed points and recover with each executor through the public launcher, offline.

A replay never runs Python: each home a Python run hands to XSH is restored from the fixture recorded from that run, and
each home XSH hands to Python is checked against the recorded one (`XshRecoveryFixture.relay`).
"""

from __future__ import annotations

import errno
import functools
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import unittest
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import test_xsh_tools_archive as archive  # noqa: E402
from test_integration import XSH  # noqa: E402
import xsh_prepared  # noqa: E402

EXECUTORS = ("python", "xsh")
TaskReport = dict[str, dict[str, str]]
CLAIM_KINDS = ("F", "D", "E", "K", "S")
DEADLINE = 600.0
LAYERS = {"base/.bashrc": "bash", "base/.config/mpv/mpv.conf": "mpv", "base/agent/.sym-dir": "", "base/agent/keep": "keep",
          "base/.codex/AGENTS.md": "agents", "base/.profile": "profile"}
GATE = """#!/bin/sh
gates='{gates}'
[ -e "$gates/$1.armed" ] || exit 0
mkdir "$gates/$1.taken" 2>/dev/null || exit 0
printf '%s\\n' "$$" > "$gates/$1.pid"
mv "$gates/$1.pid" "$gates/$1.reached"
exec dd if="$gates/$1.fifo" of=/dev/null bs=1 count=1 2>/dev/null
"""


@dataclass
class Running:
    """One `sh sync` process started in its own session, with its output in files."""

    executor: str
    process: subprocess.Popen[bytes]
    stdout: Path
    stderr: Path

    def output(self) -> str:
        return self.stdout.read_text() + self.stderr.read_text()


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshRecoveryFixture(archive.XshArchiveToolsTests):
    """Disposable homes, served releases, layer links and one-shot gates at which a real sync process blocks until released or killed."""

    maxDiff = None

    def setUp(self):
        super().setUp()
        for relative in ("host/alpine/tools-server.txt", "host/macos/Brewfile"):
            (self.root / relative).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(SOURCE.parents[1] / relative, self.root / relative)
        self._script("bin/brew", "#!/bin/sh\nexit 1\n")
        for relative, text in LAYERS.items():
            path = self.root / "dotfiles" / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        subprocess.run(["git", "init", "-q", str(self.root)], env=self.env, check=True)
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles"], env=self.env, check=True)
        self.gates = self.root / "gates"
        self.gates.mkdir()
        self._script("bin/gate", GATE.format(gates=self.gates))
        self.logs = self.root / "logs"
        self.logs.mkdir()
        self.scratch = Path(self.env["TMPDIR"])
        self.originals: dict[Path, str] = {}
        self.running: list[Running] = []
        self.addCleanup(self.reap)
        self.use("linux")
        lock = json.loads(self.lock.read_text())
        for entry in lock["tools"].values():
            (host, asset), = entry["assets"].items()
            entry["assets"] = {self.triple: dict(asset, name=asset["name"].replace(host, self.triple))}
        self.lock.write_text(json.dumps(lock))

    def reset_home(self):
        super().reset_home()
        shutil.rmtree(self.scratch)
        self.scratch.mkdir()

    def reap(self):
        for running in self.running:
            if running.process.poll() is None:
                self.kill(running)
        self.kill_gates()

    def kill_gates(self):
        """SIGKILL the process group of each process still blocked at a gate: executors start their children in groups of their own.

        A gate's `reached` marker exists only while its process blocks: releasing or disarming the gate removes it.
        """
        for reached in sorted(self.gates.glob("*.reached")):
            try:
                os.killpg(os.getpgid(int(reached.read_text())), signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
            reached.unlink()

    def gate(self, name: str) -> str:
        """Arm a one-shot gate and return the shell command a fake program runs to pass it."""
        self.kill_gates()
        self.disarm(name)
        fifo = self.gates / f"{name}.fifo"
        if not fifo.exists():
            os.mkfifo(fifo)
        (self.gates / f"{name}.armed").write_text("")
        return f"sh '{self.root}/bin/gate' {name}"

    def disarm(self, name: str):
        for suffix in ("armed", "reached"):
            (self.gates / f"{name}.{suffix}").unlink(missing_ok=True)
        shutil.rmtree(self.gates / f"{name}.taken", ignore_errors=True)

    def start(self, executor: str, *args: str) -> Running:
        env = self.xsh_env
        index = len(self.running)
        stdout, stderr = self.logs / f"{index}.out", self.logs / f"{index}.err"
        xsh_prepared.verify(env, self.root)
        with stdout.open("wb") as out, stderr.open("wb") as err:
            process = subprocess.Popen(["sh", str(self.root / "sync"), *args], env=env, stdout=out, stderr=err,
                                       stdin=subprocess.DEVNULL, start_new_session=True)
        running = Running(executor, process, stdout, stderr)
        self.running.append(running)
        return running

    def until(self, condition: Callable[[], bool], running: Running, what: str):
        """Poll for a condition the process must reach; fail at once if it exits first."""
        deadline = time.monotonic() + DEADLINE
        while not condition():
            if running.process.poll() is not None:
                self.fail(f"{running.executor} exited {running.process.returncode} before {what}:\n{running.output()}")
            if time.monotonic() > deadline:
                self.fail(f"{running.executor} did not reach {what}:\n{running.output()}")
            time.sleep(0.02)

    def reached(self, name: str, running: Running):
        self.until((self.gates / f"{name}.reached").exists, running, f"gate {name}")

    def release_gate(self, name: str):
        """Let the process blocked at gate `name` continue: it reads one byte from the FIFO and exits.

        The FIFO stays open for writing until the gate has exited: on macOS a gate reader whose writer opened and closed the
        FIFO around the reader's own open was seen blocked in its read with neither data nor end of file.
        """
        reached = self.gates / f"{name}.reached"
        gate = int(reached.read_text())
        deadline = time.monotonic() + DEADLINE
        while True:
            try:
                writer = os.open(self.gates / f"{name}.fifo", os.O_WRONLY | os.O_NONBLOCK)
                break
            except OSError as error:
                if error.errno != errno.ENXIO or time.monotonic() > deadline:
                    raise
            time.sleep(0.02)
        try:
            os.write(writer, b"\n")
            while self.alive(gate):
                if time.monotonic() > deadline:
                    self.fail(f"gate {name} did not pass")
                time.sleep(0.02)
        finally:
            os.close(writer)
        reached.unlink()

    def alive(self, pid: int) -> bool:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return False
        return True

    def kill(self, running: Running):
        """SIGKILL the executor, then the gate it is blocked at and whatever else is left in its session."""
        try:
            os.kill(running.process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        running.process.wait()
        self.kill_gates()
        try:
            os.killpg(running.process.pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass

    def finish(self, running: Running, status: int | None = 0) -> subprocess.CompletedProcess[str]:
        """Wait for a run; `status` None accepts any exit status."""
        running.process.wait(timeout=DEADLINE)
        result = subprocess.CompletedProcess(running.process.args, running.process.returncode,
                                             running.stdout.read_text(), running.stderr.read_text())
        if status is not None:
            self.assertEqual(result.returncode, status, f"{running.executor}: {result.stdout}{result.stderr}")
        self.assertNotIn("python-attempted", result.stderr)
        return result

    def complete(self, executor: str, *args: str, status: int | None = 0) -> subprocess.CompletedProcess[str]:
        return self.finish(self.start(executor, *args), status)

    def tasks(self, executor: str, *args: str, status: int | None = 0) -> dict[str, dict[str, str]]:
        """Run with `--json` and map each reported task name to its line."""
        return self.task_lines(self.complete(executor, *args, "--json", status=status))

    def inject(self, module: str, anchor: str, name: str, *, before: bool = False, when: str = "", within: str = ""):
        """Make the copied executor source pass gate `name` beside the line containing `anchor`; `when` guards it.

        The anchor must be unique, or unique after the first line containing `within`, up to the next match.
        """
        path = self.root / "tools/sync" / module
        text = self.originals.setdefault(path, path.read_text())
        lines = text.splitlines(keepends=True)
        start = next((index for index, line in enumerate(lines) if within in line), 0) if within else 0
        found = [index for index, line in enumerate(lines) if anchor in line and index >= start]
        if within:
            found = found[:1]
        self.assertEqual(len(found), 1, f"{module}: {anchor}")
        line = lines[found[0]]
        indent = line[:len(line) - len(line.lstrip())]
        argv = f'["sh", "{self.root}/bin/gate", "{name}"]'
        call = f'let _ = process.run(process.command_argv("sh", {argv}))?'
        statement = f"{indent}if {when} {{ {call} }}\n" if when else f"{indent}{call}\n"
        lines.insert(found[0] if before else found[0] + 1, statement)
        path.write_text("".join(lines))

    def restore_sources(self):
        for path, text in self.originals.items():
            path.write_text(text)
        self.originals.clear()

    def task_lines(self, result: subprocess.CompletedProcess[str]) -> dict[str, dict[str, str]]:
        tasks = json.loads(result.stdout.splitlines()[-1])["tasks"]
        return {task["name"]: task for task in tasks}

    def leftovers(self) -> list[str]:
        """Home entries a finished run never leaves: hidden staging names, per-process leases, journals and scratch."""
        home = self.root / "home"
        pattern = re.compile(r"^\.(?!sym-dir$|bashrc$|profile$|config$|codex$|local$|cache$|claude$)|\.claims$|\.pending-links$|\.tmp")
        return [str(path.relative_to(home)) for path in sorted(home.rglob("*"))
                if pattern.search(path.name) and not str(path.relative_to(home)).startswith(".local/share/buildlib/cache")]

    def scratch_files(self) -> list[str]:
        return sorted(path.name for path in self.scratch.iterdir())

    def without_claims(self, home: dict[str, tuple[Any, ...]], claims: tuple[tuple[str, str], ...]) -> dict[str, tuple[Any, ...]]:
        """The snapshot with these claims, or any of the same kind beneath their path, dropped from the record and its proofs, and without a record or proof file left empty."""
        bases = [(kind, str(self.root / "home" / relative)) for kind, relative in claims]

        def dropped(kind: str, path: str) -> bool:
            return any(kind == base_kind and (path == base or path.startswith(base + "/")) for base_kind, base in bases)

        kept: dict[str, tuple[Any, ...]] = {}
        for name, entry in home.items():
            if entry[0] != "record" or len(entry) != 3:
                kept[name] = entry
            elif isinstance(entry[2], list):
                remaining = [line for line in entry[2] if not dropped(line.partition("\t")[0], line.partition("\t")[2])]
                if remaining:
                    kept[name] = (entry[0], entry[1], remaining)
            else:
                proofs = {path: proof for path, proof in entry[2]["entries"].items() if not dropped(proof["kind"], path)}
                if proofs:
                    kept[name] = (entry[0], entry[1], dict(entry[2], entries=proofs))
        return kept


    def ordered(self, home: dict[str, tuple[Any, ...]]) -> dict[str, tuple[Any, ...]]:
        """The snapshot with each ownership record's lines sorted: a run that records a claim it could not record before activating it appends it."""
        ordered: dict[str, tuple[Any, ...]] = {}
        for name, entry in home.items():
            lines = entry[2] if entry[0] == "record" and len(entry) == 3 else None
            ordered[name] = (entry[0], entry[1], sorted(str(line) for line in lines)) if isinstance(lines, list) else entry
        return ordered

    def unrecorded(self, home: dict[str, tuple[Any, ...]], reference: dict[str, tuple[Any, ...]], kinds: tuple[str, ...]) -> tuple[tuple[str, str], ...]:
        """The claims of `kinds` in the uninterrupted run's record whose paths exist in `home` but whose record lacks them: what a killed Python run created and no later run records."""
        recorded = {line for entry in home.values() if entry[0] == "record" and len(entry) == 3 and isinstance(entry[2], list) for line in entry[2]}
        base = str(self.root / "home") + "/"
        found: list[tuple[str, str]] = []
        for entry in reference.values():
            if entry[0] == "record" and len(entry) == 3 and isinstance(entry[2], list):
                for line in entry[2]:
                    kind, _, path = line.partition("\t")
                    if kind in kinds and line not in recorded and (Path(path).is_symlink() or Path(path).exists()):
                        found.append((kind, path.removeprefix(base)))
        return tuple(found)

    def unverified(self) -> list[str]:
        """What uninstall would refuse: a recorded path that exists without a verified fingerprint matching the test's reference."""
        found = []
        for owned in sorted((self.root / "home").rglob("dl-owned")):
            manifest = Path(f"{owned}.verified.json")
            proofs = json.loads(manifest.read_text())["entries"] if manifest.exists() else {}
            lines = (line.partition("\t") for line in owned.read_text().splitlines())
            for kind, raw in sorted({(kind, raw) for kind, tab, raw in lines if tab and kind in CLAIM_KINDS and raw}):
                identity = xsh_prepared.fingerprint(Path(raw), kind) if kind != "E" else None
                if identity is not None and proofs.get(raw) != {"kind": kind, "fingerprint": identity}:
                    found.append(f"{kind} {raw}")
        return found

    def waiting_on_lease(self, running: Running) -> bool:
        """Whether the process has the writer lease file open, which it only does to wait for or hold the lease."""
        pid = running.process.pid
        descriptors = Path(f"/proc/{pid}/fd")
        if descriptors.is_dir():
            names = []
            for descriptor in descriptors.iterdir():
                try:
                    names.append(os.readlink(descriptor))
                except OSError:
                    pass
        else:
            listed = subprocess.run(["lsof", "-nP", "-a", "-p", str(pid), "-Fn"], capture_output=True, text=True)
            names = [line[1:] for line in listed.stdout.splitlines() if line.startswith("n")]
        return any(name.endswith("/dl-owned.lock") for name in names)

    def other(self, executor: str) -> str:
        return EXECUTORS[1 - EXECUTORS.index(executor)]

    def reference(self, executor: str, prepare: Callable[[], None], *commands: list[str]) -> dict[str, tuple[Any, ...]]:
        """The home one uninterrupted run of each command leaves."""
        self.reset_home()
        prepare()
        for command in commands:
            self.complete(executor, *command)
        return self.snapshot()

    def settled(self, executor: str, goals: list[str]):
        """`plan` and `doctor` report every goal current and nothing in conflict."""
        for command, status in (("plan", 0), ("doctor", None)):
            tasks = self.tasks(executor, command, status=status)
            self.assertEqual([name for name, task in tasks.items() if task["state"] == "conflict"], [], command)
            self.assertEqual([goal for goal in goals if goal in tasks and tasks[goal]["state"] not in ("current", "check")], [], command)

    def runnable(self) -> tuple[str, ...]:
        """The executors this run starts: a replay starts no Python."""
        return ("xsh",)

    def capture(self) -> xsh_prepared.HomeSnapshot:
        return xsh_prepared.capture(self.root / "home", self.root)

    def relay(self, steps: Sequence[tuple[str, Callable[[], TaskReport | None]]]) -> list[TaskReport | None]:
        """Run each step, by its executor, on the home the step before it left, and return what each returned.

        A recorded step returns None. Where Python hands the home to XSH, it is
        restored from the fixture recorded from that Python run; where XSH hands it to Python, the home XSH left is checked
        against the recorded one, which the recorded Python step took over.
        """
        results: list[TaskReport | None] = []
        previous = ""
        for executor, step in steps:
            if (previous, executor) == ("python", "xsh"):
                xsh_prepared.restore(xsh_prepared.given(self.fixture), self.root / "home", self.root)
            elif (previous, executor) == ("xsh", "python"):
                self.fixture.check(self.capture())
            results.append(step() if executor in self.runnable() else None)
            previous = executor
        return results

    def interrupt(self, executor: str, command: list[str], arm: Callable[[], str]):
        """SIGKILL a run by `executor` at the gate `arm()` arms, and put the sources back."""
        name = arm()
        running = self.start(executor, *command)
        self.reached(name, running)
        self.kill(running)
        self.disarm(name)
        self.restore_sources()


class XshRecoveryTests(XshRecoveryFixture):
    """Kill each executor at one gate, then recover the home with each executor."""

    def interrupted(self, command: list[str], task: str, prepare: Callable[[], None], arm: Callable[[], str],
                    stranded: Callable[[dict[str, tuple[Any, ...]], dict[str, dict[str, str]]], None],
                    recovered: str = "applied"):
        """After the kill nothing partial is current; one rerun by either executor converges to an uninterrupted run's home.

        The killed run, the recovering run and the other executor's rerun, which changes nothing, hand the home on through
        `relay()`, and the recovered home equals the uninterrupted run's, ownership record and proofs included.
        """
        references = {executor: self.reference(executor, prepare, ["plan"], command) for executor in self.runnable()}
        for killed in EXECUTORS:
            for recovering in EXECUTORS:
                with self.subTest(killed=killed, recovering=recovering):
                    self.reset_home()
                    prepare()
                    self.relay([(killed, functools.partial(self.interrupt, killed, command, arm)),
                                (recovering, functools.partial(self.recover, recovering, killed, command, task, stranded, references, recovered)),
                                (self.other(recovering), functools.partial(self.rerun, self.other(recovering), command, task))])

    def recover(self, executor: str, killed: str, command: list[str], task: str,
                stranded: Callable[[dict[str, tuple[Any, ...]], dict[str, dict[str, str]]], None],
                references: dict[str, dict[str, tuple[Any, ...]]], recovered: str):
        home = self.snapshot()
        stranded(home, self.tasks(executor, "plan"))
        lost = self.unrecorded(home, references[executor], ("E", "F", "D") if recovered == "current" else ("E",))
        if killed == "xsh":
            self.assertEqual(lost, ())
        expected = self.without_claims(references[executor], lost)
        abandoned = self.scratch_files()
        self.assertEqual(self.tasks(executor, *command)[task]["state"], recovered)
        self.assertEqual(self.leftovers(), [])
        self.assertEqual(self.scratch_files(), abandoned)
        self.assertEqual(self.ordered(self.snapshot()), self.ordered(expected))
        self.assertEqual(self.unverified(), [])
        self.settled(executor, [task])

    def rerun(self, executor: str, command: list[str], task: str):
        recovered = self.snapshot()
        self.assertIn(self.tasks(executor, *command)[task]["state"], ("current", "applied"))
        self.assertEqual(self.snapshot(), recovered)

    def absent(self, tool: str):
        """For a tool outside the default set, which `plan` does not observe: no launcher, current link or release record."""
        def check(home: dict[str, tuple[Any, ...]], plan: dict[str, dict[str, str]]):
            self.assertNotIn(f"tool:{tool}", plan)
            self.assertEqual([name for name in home if name.startswith((".local/bin/", ".local/state/dl/")) or name.endswith("/current")], [])
        return check

    def not_current(self, task: str):
        def check(home: dict[str, tuple[Any, ...]], plan: dict[str, dict[str, str]]):
            self.assertEqual(plan[task]["state"], "apply", plan[task])
        return check

    def test_bundle_download(self):
        """bctl's archive is half written when `gh release download` stalls; nothing of bctl is installed."""
        served = self.root / "gh-served"

        def prepare():
            self.bctl_release()

        def arm():
            gate = self.gate("download")
            gh = self.root / "bin/gh"
            stall = (f'case "$1 $2 $7" in "release download "*.tar.xz) head -c 64 \'{served}\'/"$3"/"$7" > "$9"/"$7"; {gate} ;; esac\n'
                     'case "$1 $2" in')
            gh.write_text(gh.read_text().replace('case "$1 $2" in', stall, 1))
            return "download"

        self.interrupted(["tools", "bctl"], "tool:bctl", prepare, arm, self.absent("bctl"))

    def test_bundle_staged(self):
        """ffmpeg stalls in its staged runtime's `-version` check, after download and extraction."""
        gate = f"[ \"$1\" != -version ] || sh '{self.root}/bin/gate' staged\n"

        def configure(spec):
            spec.programs["ffmpeg"] = spec.programs["ffmpeg"].replace(b"#!/bin/sh\n", f"#!/bin/sh\n{gate}".encode(), 1)

        def prepare():
            self.ffmpeg_release(configure=configure)

        def arm():
            self.gate("staged")
            return "staged"

        self.interrupted(["tools", "ffmpeg"], "tool:ffmpeg", prepare, arm, self.absent("ffmpeg"))

    def test_binary_staged_before_activation(self):
        """fastermod is staged and made executable in `~/.local/bin`, not yet renamed over the launcher."""
        def prepare():
            self.release("fastermod")

        def arm():
            self.gate("staged")
            self.inject("sync_release_tools.xsh", "staged.chmod(457)?", "staged")
            return "staged"

        self.interrupted(["tools", "fastermod"], "tool:fastermod", prepare, arm, self.not_current("tool:fastermod"))

    def test_launchers_mid_activation(self):
        """git has switched `current` and linked its first launcher, not the rest."""
        def arm():
            self.gate("launcher")
            self.inject("sync_locked.xsh", "link_symlink(fp\"{site.dest}/{name}\", wants.get(name)?)?", "launcher",
                        when="name == activation.launchers[0]")
            return "launcher"

        self.interrupted(["tools", "git"], "tool:git", lambda: None, arm, self.not_current("tool:git"))

    def test_ownership_record_write(self):
        """fd is linked and current, and its claims sit in a temporary record not yet renamed into place.

        The run recorded its claims before it activated fd, so the next run proves them and uninstall removes fd.
        """
        def arm():
            self.gate("record")
            self.inject("sync_ownership.xsh", "file.write(value, mode: mode)?", "record", when='dest.name().ends_with(".verified.json") and "\\"\\"" not in value')
            return "record"

        def stranded(home, plan):
            self.assertEqual(plan["tool:fd"]["state"], "check")

        self.interrupted(["tools", "fd"], "tool:fd", lambda: None, arm, stranded, recovered="current")

    def test_links_mid_apply(self):
        """The first link exists and is journaled, but not yet recorded."""
        def arm():
            self.gate("link")
            self.inject("sync_links.xsh", 'owner = own(owner, "F", action.path)?', "link", before=True)
            return "link"

        self.interrupted(["links"], "links", lambda: None, arm, self.not_current("links"))

    def test_links_journal_write(self):
        """The first link's stage exists and its journal entry is unpublished."""
        def arm():
            self.gate("journal")
            self.inject("sync_links.xsh", "root.write_atomic(Path(entry.journal.name()).require(RelPath)?", "journal", before=True)
            return "journal"

        self.interrupted(["links"], "links", lambda: None, arm, self.not_current("links"))

    def test_malformed_snapshot_keeps_the_existing_home(self):
        self.reset_home()
        home = self.root / "home"
        marker = home / "keep"
        marker.write_text("original")
        with self.assertRaisesRegex(ValueError, "home snapshot"):
            xsh_prepared.restore({"entries": {"keep": None}, "hardlinks": []}, home, self.root)
        self.assertEqual(marker.read_text(), "original")

    @unittest.skipIf(xsh_prepared.updating(), "replays a recorded fixture")
    def test_a_corrupted_recording_fails_the_replay(self):
        """The home a killed Python `links` left is recovered as recorded, and not once its journal stops identifying the stage."""
        recorded = json.loads((xsh_prepared.FIXTURES / self.fixture.module / "XshRecoveryTests.test_links_mid_apply.json").read_text())
        stranded = next(home for home in recorded if home["hardlinks"])
        journal, = (name for name in stranded["entries"] if ".pending-links/" in name)
        corrupted = json.loads(json.dumps(stranded))
        corrupted["entries"][journal] = corrupted["entries"][journal].replace('"$STAGE"', f'"{xsh_prepared.GONE}"')
        self.assertNotEqual(corrupted, stranded)
        directory = self.root / "corrupted"
        directory.mkdir()

        def recover():
            self.assertEqual(self.tasks("xsh", "links")["links"]["state"], "applied")
            self.assertEqual(self.leftovers(), [])

        for home in (stranded, corrupted):
            (directory / self.fixture.path.name).write_text(json.dumps([home]))
            self.fixture = xsh_prepared.Fixture(self, self.root, directory)
            self.reset_home()
            if home is stranded:
                self.relay([("python", lambda: None), ("xsh", recover)])
            else:
                with self.assertRaises(self.failureException):
                    self.relay([("python", lambda: None), ("xsh", recover)])

    def test_tools_sweeps_beside_records_under_state_home(self):
        """XSH `tools` takes its lease and keeps its records under `XDG_STATE_HOME`: a killed run's debris there is removed when it takes that lease."""
        state = self.root / "xdg-state"
        self.setenv("XDG_STATE_HOME", str(state))
        records = state / "sync"
        records.mkdir(parents=True)
        debris = ["dl-owned.999999.claims", ".dl-owned.Ab12Cd.tmp", ".dl-owned.tmp.999999.1"]
        for name in debris:
            (records / name).write_text("")
        self.assertEqual(self.tasks("xsh", "tools", "fd")["tool:fd"]["state"], "applied")
        self.assertEqual([name for name in debris if (records / name).exists()], [])
        self.assertTrue(any(line.endswith("/.local/bin/fd") for line in (records / "dl-owned").read_text().splitlines()))


def load_tests(loader, standard_tests, pattern):
    """Run only this module's tests, not the inherited integration, release and archive tests."""
    names = [name for name in vars(XshRecoveryTests) if name.startswith("test_")]
    return unittest.TestSuite(loader.loadTestsFromName(name, XshRecoveryTests) for name in names)


if __name__ == "__main__":
    unittest.main()
