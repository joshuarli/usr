#!/usr/bin/env python3
from __future__ import annotations

import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
BENCH = ROOT / "tools/bench/bench.py"
WORK = ROOT / ".work/tmp"
_spec = importlib.util.spec_from_file_location("bench_under_test", BENCH)
assert _spec is not None and _spec.loader is not None
bench = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = bench
_spec.loader.exec_module(bench)

LINKS = {".zshrc": "../src/.zshrc", ".config/app/a": "../../../src/a", ".config/app/b": "../../../src/b", ".claude/skills": "../.agents/skills"}
SENTINELS = {bench.HOME_SENTINEL: bench.SENTINEL_DATA}
TOOL_SENTINELS = {bench.BIN_SENTINEL: bench.SENTINEL_DATA}


def materialize(home: Path, files: dict[str, bench.Entry], records: dict[str, str]) -> None:
    for rel, entry in sorted(files.items()):
        path = home / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        if entry.kind == "dir":
            path.mkdir(exist_ok=True)
        elif entry.kind == "symlink":
            os.symlink(entry.text, path)
        else:
            path.write_bytes(entry.data or b"")
            path.chmod(0o755 if entry.executable else 0o644)
    (home / bench.OWNED).write_text("".join(f"{kind}\t{home / rel}\n" for rel, kind in sorted(records.items())), encoding="utf-8")
    claims = {str(home / rel): kind for rel, kind in records.items() if kind in ("F", "D")}
    proven = {path: {"kind": claims[path], "fingerprint": value} for path, value in bench.fingerprints(claims).items()}
    (home / (bench.OWNED + ".verified.json")).write_text(json.dumps({"schema": 1, "entries": proven}), encoding="utf-8")


def links_home(home: Path, texts: dict[str, str]) -> Path:
    home = Path(os.path.realpath(home))
    materialize(home, *bench.links_layout(texts, SENTINELS))
    return home


def tools_home(home: Path) -> Path:
    home = Path(os.path.realpath(home))
    materialize(home, *bench.tools_layout(home, TOOL_SENTINELS))
    return home


def drop_line(path: Path, needle: str) -> None:
    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
    kept = [line for line in lines if needle not in line]
    assert len(kept) == len(lines) - 1, needle
    path.write_text("".join(kept), encoding="utf-8")


def run(script: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run([sys.executable, "-I", str(script), *args], capture_output=True, text=True, timeout=120)


class BenchTests(unittest.TestCase):
    def test_a_run_whose_output_fails_validation_exits_nonzero_without_timings(self):
        WORK.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            copy = Path(tmp)
            (copy / "tools/bench").mkdir(parents=True)
            shutil.copy2(BENCH, copy / "tools/bench/bench.py")
            (copy / "TODO.md").write_text((ROOT / "TODO.md").read_text(encoding="utf-8"), encoding="utf-8")
            shim = copy / "dotfiles/base/.local/bin/todo"
            shim.parent.mkdir(parents=True)
            shim.write_text(
                '#!/bin/sh\n'
                'case "$1" in\n'
                '    check) printf \'%s\\n\' \'{"ok":true,"errors":[]}\' ;;\n'
                '    list) printf \'%s\\n\' \'{"tickets":[],"next":1}\' ;;\n'
                'esac\n',
                encoding="utf-8",
            )
            shim.chmod(0o755)
            result = run(copy / "tools/bench/bench.py", "--only", "todo-list", "--rounds", "1")
            self.assertEqual(1, result.returncode, result.stderr)
            self.assertIn("todo-list round 1: todo list returned 0 tickets and Next 1", result.stderr)
            self.assertNotIn("todo-list", result.stdout)
            self.assertEqual([], os.listdir(copy / ".work/bench"))

    def test_valid_runs_report_interleaved_wall_cpu_and_rss(self):
        result = run(BENCH, "--only", "todo-check,todo-list", "--rounds", "2", "--json")
        self.assertEqual(0, result.returncode, result.stderr)
        rows = {row["name"]: row for row in json.loads(result.stdout)["workloads"]}
        self.assertEqual({"todo-check", "todo-list"}, set(rows))
        for row in rows.values():
            self.assertEqual(2, row["rounds"])
            self.assertLessEqual(row["wall_min_ms"], row["wall_median_ms"])
            self.assertLessEqual(row["wall_median_ms"], row["wall_max_ms"])
            self.assertGreater(row["cpu_median_ms"], 0)
            self.assertGreater(row["maxrss_mib"], 1)

    def test_work_directory_holds_the_scratch_fixture_and_is_left_empty(self):
        WORK.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            work = Path(tmp) / "bench"
            kept = run(BENCH, "--list", "--keep", "--work", str(work))
            self.assertEqual(0, kept.returncode, kept.stderr)
            [scratch] = os.listdir(work)
            self.assertIn(f"fixture kept: {work / scratch}", kept.stderr)
            shutil.rmtree(work / scratch)
            removed = run(BENCH, "--list", "--work", str(work))
            self.assertEqual(0, removed.returncode, removed.stderr)
            self.assertEqual([], os.listdir(work))

    def test_the_xsh_override_needs_a_complete_runtime(self):
        WORK.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            runtime = Path(tmp)
            xsh = runtime / "xsh"
            xsh.write_text("#!/bin/sh\n", encoding="utf-8")
            xsh.chmod(0o755)
            self.assertEqual(2, run(BENCH, "--list", "--xsh", str(xsh)).returncode)
            self.assertEqual(2, run(BENCH, "--list", "--xsh", str(xsh), "--xsh-buildlib", str(runtime)).returncode)
            (runtime / "install.xsh").write_text("", encoding="utf-8")
            listed = run(BENCH, "--list", "--xsh", str(xsh), "--xsh-buildlib", str(runtime))
            self.assertEqual(0, listed.returncode, listed.stderr)
            names = [line.split()[0] for line in listed.stdout.splitlines()]
            self.assertIn("sync-links-fresh.xsh", names)
            self.assertFalse([name for name in names if name.endswith(".python")])
            self.assertEqual(2, run(BENCH, "--list", "--xsh", str(xsh), "--xsh-buildlib", str(runtime), "--xsh-prepared", "warm").returncode)
            for state in ("off", "miss", "hit"):
                self.assertEqual(0, run(BENCH, "--list", "--xsh", str(xsh), "--xsh-buildlib", str(runtime), "--xsh-prepared", state).returncode)

    def test_the_sync_rows_exist_without_runtime_flags_and_none_is_python(self):
        listed = run(BENCH, "--list")
        self.assertEqual(0, listed.returncode, listed.stderr)
        names = [line.split()[0] for line in listed.stdout.splitlines()]
        for row in ("sync-list", "sync-links-fresh", "sync-links-converged", "sync-tools-warm", "sync-tools-mixed", "sync-plan"):
            self.assertIn(f"{row}.xsh", names)
        self.assertEqual([], [name for name in names if name.endswith(".python")])

    def test_todo_journeys_launch_todo_directly(self):
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            fixture = bench.Fixture(Path(tmp))
            launcher = str(bench.BIN / "todo")
            rows = {row.name: row for row in bench.workloads(fixture) if row.name.startswith("todo-")}
            self.assertEqual({"todo-list", "todo-check", "todo-add"}, set(rows))
            with patch.object(bench, "measure", wraps=bench.measure) as measure:
                for name, args in (
                    ("todo-list", ("list", "--json")),
                    ("todo-check", ("check", "--json")),
                    ("todo-add", ("add", "--json", "-")),
                ):
                    with self.subTest(row=name):
                        invocation = rows[name].prepare()
                        self.assertEqual((launcher, *args), invocation.argv)
                        rows[name].validate(bench.measure(invocation))
                self.assertEqual((launcher, "check", "--json"), measure.call_args_list[0].args[0].argv)

    def test_every_row_named_for_an_executor_launches_that_executor(self):
        WORK.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            root = Path(tmp)
            calls = root / "calls"
            runtime = root / "runtime"
            fakebin = root / "fakebin"
            runtime.mkdir()
            fakebin.mkdir()
            xsh = runtime / "xsh"
            xsh.write_text(f'#!/bin/sh\necho "$*" >> "{calls}"\n', encoding="utf-8")
            (runtime / "install.xsh").write_text("", encoding="utf-8")
            curl = fakebin / "curl"
            curl.write_text("#!/bin/sh\nexit 22\n", encoding="utf-8")
            for script in (xsh, curl):
                script.chmod(0o755)
            fixture = bench.Fixture(root / "fixture", (xsh, runtime))
            fixture.scratch.mkdir()
            linked = fixture.scratch / "linked"
            linked.mkdir()
            fixture.linked_home = lambda: linked
            fixture.seeded_home = lambda name, installed: fixture.fresh(name)
            rows = [row for row in bench.workloads(fixture) if "." in row.name]
            self.assertGreaterEqual(len(rows), 6)
            for row in rows:
                with self.subTest(row=row.name):
                    self.assertEqual("xsh", row.name.rpartition(".")[2], "no executor but xsh exists")
                    calls.write_text("", encoding="utf-8")
                    prepared = row.prepare()
                    env = dict(prepared.env, PATH=f"{fakebin}:/usr/bin:/bin")
                    subprocess.run(prepared.argv, cwd=prepared.cwd, env=env, capture_output=True, timeout=60)
                    launched = calls.read_text(encoding="utf-8").splitlines()
                    self.assertEqual(1, len(launched), f"{row.name} launched {launched}")
                    self.assertIn("tools/sync/sync.xsh", launched[0])


class OracleTests(unittest.TestCase):
    def setUp(self):
        WORK.mkdir(parents=True, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(dir=WORK)
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def home(self, name: str = "home") -> Path:
        path = self.root / name
        path.mkdir()
        return path

    def rejects(self, call, *args):
        with self.assertRaises(bench.Invalid):
            call(*args)

    def test_a_correct_links_home_is_accepted(self):
        home = links_home(self.home(), LINKS)
        bench.check_links_home(home, LINKS, SENTINELS)

    def test_the_right_symlink_count_under_unrelated_names_is_rejected(self):
        wrong = {f".unrelated/{index}": "../nonexistent" for index in range(len(LINKS))}
        home = links_home(self.home(), wrong)
        self.assertEqual(len(LINKS), sum(1 for base, dirs, files in os.walk(home) for n in (*dirs, *files) if os.path.islink(os.path.join(base, n))))
        self.rejects(bench.check_links_home, home, LINKS, SENTINELS)

    def test_the_right_link_names_with_wrong_destinations_are_rejected(self):
        home = links_home(self.home(), {rel: "../nonexistent" for rel in LINKS})
        self.rejects(bench.check_links_home, home, LINKS, SENTINELS)

    def test_a_link_replaced_by_a_file_is_rejected(self):
        home = links_home(self.home(), LINKS)
        (home / ".zshrc").unlink()
        (home / ".zshrc").write_text("x", encoding="utf-8")
        self.rejects(bench.check_links_home, home, LINKS, SENTINELS)

    def test_a_missing_sentinel_or_leftover_journal_is_rejected(self):
        home = links_home(self.home("gone"), LINKS)
        (home / bench.HOME_SENTINEL).unlink()
        self.rejects(bench.check_links_home, home, LINKS, SENTINELS)
        home = links_home(self.home("leftover"), LINKS)
        (home / ".local/state/sync/.dl-owned-tmp").write_text("x", encoding="utf-8")
        self.rejects(bench.check_links_home, home, LINKS, SENTINELS)

    def test_a_missing_ownership_record_is_rejected(self):
        home = links_home(self.home("record"), LINKS)
        drop_line(home / bench.OWNED, f"F\t{home}/.zshrc")
        self.rejects(bench.check_links_home, home, LINKS, SENTINELS)
        home = links_home(self.home("manifest"), LINKS)
        path = home / (bench.OWNED + ".verified.json")
        value = json.loads(path.read_text(encoding="utf-8"))
        del value["entries"][str(home / ".zshrc")]
        path.write_text(json.dumps(value), encoding="utf-8")
        self.rejects(bench.check_links_home, home, LINKS, SENTINELS)

    def test_a_tampered_ownership_fingerprint_is_rejected(self):
        home = links_home(self.home(), LINKS)
        path = home / (bench.OWNED + ".verified.json")
        value = json.loads(path.read_text(encoding="utf-8"))
        value["entries"][str(home / ".zshrc")]["fingerprint"] = "0" * 64
        path.write_text(json.dumps(value), encoding="utf-8")
        self.rejects(bench.check_links_home, home, LINKS, SENTINELS)

    def test_an_empty_state_directory_is_tolerated_only_where_declared(self):
        home = links_home(self.home(), LINKS)
        (home / ".local/state/dl").mkdir()
        self.rejects(bench.check_links_home, home, LINKS, SENTINELS)
        bench.check_links_home(home, LINKS, SENTINELS, bench.PLAN_STATE_DIRS)
        (home / ".local/state/dl/leftover").write_text("x", encoding="utf-8")
        self.rejects(bench.check_links_home, home, LINKS, SENTINELS, bench.PLAN_STATE_DIRS)

    def test_a_modified_converged_home_is_rejected(self):
        home = links_home(self.home(), LINKS)
        before = bench.identities(home)
        bench.check_unchanged(before, bench.identities(home))
        (home / ".zshrc").unlink()
        os.symlink(LINKS[".zshrc"], home / ".zshrc")
        self.rejects(bench.check_unchanged, before, bench.identities(home))

    def test_a_correct_tools_home_is_accepted(self):
        bench.check_tools_home(tools_home(self.home()), TOOL_SENTINELS)

    def test_executables_with_unrelated_bytes_and_no_receipt_are_rejected(self):
        home = tools_home(self.home("good"))
        shutil.rmtree(home)
        home.mkdir()
        for name in ("fd", "git", "gluon-build", "python3"):
            script = home / ".local/bin" / name
            script.parent.mkdir(parents=True, exist_ok=True)
            script.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
            script.chmod(0o755)
        (home / bench.BIN_SENTINEL).write_bytes(bench.SENTINEL_DATA)
        self.assertTrue(all(os.access(home / ".local/bin" / name, os.X_OK) for name in ("fd", "git", "gluon-build", "python3")))
        self.rejects(bench.check_tools_home, home, TOOL_SENTINELS)

    def test_a_launcher_pointing_at_other_bytes_is_rejected(self):
        home = tools_home(self.home())
        (home / ".local/bin/fd").unlink()
        script = home / "elsewhere"
        script.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
        script.chmod(0o755)
        os.symlink(script, home / ".local/bin/fd")
        self.rejects(bench.check_tools_home, home, TOOL_SENTINELS)

    def test_a_tool_payload_with_changed_bytes_is_rejected(self):
        home = tools_home(self.home())
        payload = home / bench.CACHE / "fd" / bench.digest("fd") / "fd"
        payload.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
        self.rejects(bench.check_tools_home, home, TOOL_SENTINELS)

    def test_a_missing_tool_ownership_record_or_receipt_is_rejected(self):
        for name in ("launcher", "payload", "state"):
            home = tools_home(self.home(name))
            needle = {"launcher": f"F\t{home}/.local/bin/git-shell", "payload": f"D\t{home}/{bench.CACHE}/gluon", "state": f"F\t{home}/.local/state/dl/fd"}[name]
            drop_line(home / bench.OWNED, needle)
            self.rejects(bench.check_tools_home, home, TOOL_SENTINELS)
        home = tools_home(self.home("receipt"))
        (home / ".local/state/dl/git").unlink()
        self.rejects(bench.check_tools_home, home, TOOL_SENTINELS)
        home = tools_home(self.home("stale"))
        (home / ".local/state/dl/git").write_text(bench.digest("fd") + "\n", encoding="utf-8")
        self.rejects(bench.check_tools_home, home, TOOL_SENTINELS)

    def test_tools_staging_leftovers_are_rejected(self):
        home = tools_home(self.home())
        (home / ".local/bin/.fd.staged").write_text("x", encoding="utf-8")
        self.rejects(bench.check_tools_home, home, TOOL_SENTINELS)


class PlanOracleTests(unittest.TestCase):
    SERVER = ("fd", "rg", "fs", "zzz", "git")

    def report(self, wanted, **states):
        tasks = [{"name": name, "state": states.get(name, sorted(allowed)[0]), "detail": "links match" if name == "links" else ""}
                 for name, allowed in wanted.items()]
        counts = {"conflict": 0, "apply": 0, "check": 0, "current": 0, "login": 0, "warn": 0}
        for task in tasks:
            counts[task["state"]] += 1
        return {"tasks": tasks, "counts": counts}

    def test_the_expected_inventory_follows_the_server_profile(self):
        wanted = bench.plan_expectation(self.SERVER, "linux", False, False)
        self.assertEqual({"links", "tool:fd", "tool:rg", "tool:zzz", "tool:git", "claude-mcp", "pi-mcp", "opencode-mcp"}, set(wanted))
        self.assertNotIn("tool:zzz", bench.plan_expectation(self.SERVER, "darwin", False, False))
        self.assertIn("host:alpine", bench.plan_expectation(self.SERVER, "linux", True, False))
        self.assertNotIn("claude-mcp", bench.plan_expectation(self.SERVER, "linux", False, True))

    def test_the_complete_inventory_is_accepted(self):
        wanted = bench.plan_expectation(self.SERVER, "linux", True, False)
        bench.check_plan(self.report(wanted), wanted)

    def test_a_plan_with_only_the_links_task_is_rejected(self):
        wanted = bench.plan_expectation(self.SERVER, "linux", False, False)
        only_links = {"tasks": [{"name": "links", "state": "current", "detail": "links match"}], "counts": {"conflict": 0, "current": 1}}
        with self.assertRaises(bench.Invalid):
            bench.check_plan(only_links, wanted)

    def test_a_wrong_state_extra_or_duplicate_task_is_rejected(self):
        wanted = bench.plan_expectation(self.SERVER, "linux", False, False)
        for mutate in (lambda r: r["tasks"][1].update(state="current"),
                       lambda r: r["tasks"].append({"name": "tool:extra", "state": "apply", "detail": ""}),
                       lambda r: r["tasks"].append(dict(r["tasks"][1])),
                       lambda r: r["counts"].update(conflict=1)):
            report = self.report(wanted)
            mutate(report)
            with self.assertRaises(bench.Invalid):
                bench.check_plan(report, wanted)


class ManifestTests(unittest.TestCase):
    def test_the_link_manifest_follows_layers_markers_and_declared_links(self):
        WORK.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            root = Path(tmp) / "repo"
            for rel in ("dotfiles/base/.zshrc", "dotfiles/base/.config/app/.sym-dir", "dotfiles/base/.config/app/nested/file",
                        "dotfiles/base/.agents/skills/.sym-dir", "dotfiles/base/.agents/skills/one/SKILL.md", "dotfiles/base/.off/file",
                        "dotfiles/linux/.profile", "dotfiles/darwin/.other"):
                (root / rel).parent.mkdir(parents=True, exist_ok=True)
                (root / rel).write_text("x", encoding="utf-8")
            bench.git(root, "init", "-q")
            bench.git(root, "add", "-A")
            specs = bench.link_manifest(root, "linux", lambda rel: not str(rel).startswith(".off"))
            self.assertEqual({".zshrc", ".config/app", ".agents/skills", ".claude/skills", ".profile"}, set(specs))
            home = Path(tmp) / "home"
            home.mkdir()
            texts = bench.link_texts(specs, home)
            base = (root / "dotfiles/base").resolve()
            self.assertEqual(os.path.relpath(base / ".zshrc", os.path.realpath(home)), texts[".zshrc"])
            self.assertEqual(os.path.relpath(base / ".config/app", os.path.realpath(home) + "/.config"), texts[".config/app"])
            self.assertEqual("../.agents/skills", texts[".claude/skills"])


if __name__ == "__main__":
    unittest.main()
