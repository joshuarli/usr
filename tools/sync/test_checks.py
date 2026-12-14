from __future__ import annotations

import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import checks  # noqa: E402
from checks import Area, Change, Check, Host  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / ".work" / "tmp"
ALL = frozenset({"node", "npm", "dash", "shellcheck", "uvx", "busybox"})
LINUX = Host("linux", ALL, lambda: None, lambda: False)
DARWIN = Host("darwin", ALL, lambda: None, lambda: False)
PER_PUSH_XSH = {"xsh-json-text", "xsh-lock", "xsh-prepared", "xsh-capabilities", "xsh-auth", "xsh-pi-tasks", "xsh-host", "xsh-fleet", "xsh-uninstall", "xsh-recovery",
                "xsh-rollback", "xsh-tools-bundles", "xsh-tools-harness-a", "xsh-tools-harness-b", "xsh-tools-node", "xsh-tools-pi",
                "xsh-tools-release", "xsh-ownership", "xsh-concurrency", "xsh-acquire", "xsh-links", "xsh-integration"}
SLOW_XSH = {"xsh-bridges", "xsh-doctor", "xsh-tools-archive"}
REPLAYED_XSH = {"xsh-auth", "xsh-bridges", "xsh-capabilities", "xsh-concurrency", "xsh-doctor", "xsh-fleet", "xsh-host", "xsh-integration", "xsh-json-text", "xsh-links", "xsh-ownership", "xsh-pi-tasks", "xsh-prepared", "xsh-recovery", "xsh-rollback", "xsh-tools-archive", "xsh-tools-bundles", "xsh-tools-harness-a", "xsh-tools-harness-b", "xsh-tools-node", "xsh-tools-pi", "xsh-tools-release", "xsh-uninstall"}


def no_shebang(_: str) -> str:
    return ""


def ids(plan: checks.Plan) -> list[str]:
    return [p.check.id for p in plan.checks]


class PlannerTests(unittest.TestCase):
    def test_workflow_lint_checks_follow_sources_and_workflow_changes(self):
        for path, parity in (
            (".github/workflows/ci.yml", False),
            (".github/workflows/actions.lock", False),
            ("action.yml", False),
            ("actions/setup/action.yaml", False),
            ("tools/workflow-lint/src/main.xsh", True),
            ("dotfiles/base/.local/bin/workflow-lint", True),
            ("bootstrap/xsh-runtime.lock", True),
        ):
            with self.subTest(path=path):
                plan = checks.plan([Change(path)], LINUX, no_shebang)
                commands = {item.check.argv for item in plan.checks if not item.skip}
                self.assertIn(("sh", "tools/workflow-lint/check.sh", "default"), commands)
                self.assertEqual(parity, ("sh", "tools/workflow-lint/check.sh", "parity") in commands)

    def test_standards_changes_run_xsh_against_the_recorded_corpus(self):
        for path in ("tools/standards/standards.xsh", "tools/standards/manifest.xsh",
                     "tools/standards/reference-corpus.jsonl", "dotfiles/base/.local/bin/standards"):
            with self.subTest(path=path):
                plan = checks.plan([Change(path)], LINUX, no_shebang)
                commands = [item.check.argv for item in plan.checks if not item.skip]
                self.assertIn(("sh", "tools/standards/reference-corpus.sh", "check"), commands)

    def test_standard_edits_require_current_manifest_without_cargo(self):
        plan = checks.plan([Change("dotfiles/base/.agents/standards/python.md")], LINUX, no_shebang)
        commands = [item.check.argv for item in plan.checks if not item.skip]
        self.assertIn(("dotfiles/base/.local/bin/standards", "manifest", "--check"), commands)
        self.assertIn(("dotfiles/base/.local/bin/standards", "check"), commands)

    def test_workflow_lock_check_requires_actions_lock_and_verifies_the_full_directory(self):
        check = checks.BY_ID["actions-lock"]
        for path in (".github/workflows/ci.yml", ".github/workflows/actions.lock"):
            with self.subTest(path=path):
                change = [Change(path)]
                missing = checks.plan(change, LINUX, no_shebang, (check,)).checks[0]
                self.assertEqual("requires gh on PATH", missing.skip)

                with mock.patch.object(checks.shutil, "which", return_value="/bin/gh"), \
                        mock.patch.object(checks.subprocess, "run") as run:
                    run.return_value.returncode = 1
                    host = checks.host_facts((check,))
                    unsupported = checks.plan(change, host, no_shebang, (check,)).checks[0]
                    self.assertEqual("requires gh actions-lock; run sh sync tools gh", unsupported.skip)
                    self.assertEqual(("gh", "actions-lock", "--version"), run.call_args_list[0].args[0])

                    run.return_value.returncode = 0
                    host = checks.host_facts((check,))
                    supported = checks.plan(change, host, no_shebang, (check,)).checks[0]
                    self.assertIsNone(supported.skip)
                    self.assertEqual(("gh", "actions-lock", "--verify-local", "--fail-on-warning"), supported.argv)

    def test_doctor_change_selects_the_replay_with_a_reason(self):
        path = "tools/sync/sync_doctor.xsh"
        plan = checks.plan([Change(path)], LINUX, no_shebang)
        doctor = next(p for p in plan.checks if p.check.id == "xsh-doctor")
        self.assertEqual(((path, "tools/sync/*.xsh"),), doctor.reasons)

    def test_instruction_text_selects_every_test_that_pins_it(self):
        pins = {
            "dotfiles/base/.agents/instructions/lean.md": {"decide", "orchestrate", "policy-generated", "instructions"},
            "dotfiles/base/.agents/instructions/AGENTS.md": {"decide", "orchestrate", "policy-generated", "instructions"},
            "dotfiles/base/.agents/instructions/lean.claude.md": {"decide", "orchestrate", "policy-generated", "instructions"},
            "dotfiles/base/.agents/instructions/normal.claude.md": {"decide", "orchestrate", "policy-generated", "instructions"},
            "dotfiles/base/.agents/instructions/bootstrap.md": {"decide", "skills-campaign", "instructions"},
            "dotfiles/base/.agents/skills/do/SKILL.md": {"decide", "skills"},
            "dotfiles/base/.agents/skills/orchestrate/SKILL.md": {"decide", "orchestrate", "policy-generated", "pi-profile"},
        }
        for path, expected in pins.items():
            selected = set(ids(checks.plan([Change(path)], LINUX, no_shebang)))
            self.assertLessEqual(expected, selected, path)

    def test_native_agent_and_adapter_changes_select_their_validators(self):
        pins = {
            "tools/sync/checks.py": {"sync-checks"},
            "tools/sync/test_checks.py": {"sync-checks"},
            "dotfiles/base/.copilot/settings.json": {"orchestrate"},
            "dotfiles/base/.copilot/agents/usr-scout.agent.md": {"policy-generated", "orchestrate"},
            "dotfiles/base/.commandcode/agents/usr-scout.md": {"policy-generated", "orchestrate"},
            "dotfiles/base/.gemini/config/agents/usr-scout.md": {"policy-generated"},
            "tools/policy/policy.generated.json": {"orchestrate"},
            "tools/pi-subagent-bridge/src/capabilities.ts": {"policy-generated", "policy-generator", "capability-inventory"},
            "docs/subagents.html": {"policy-visualization"},
            "tools/policy/subagent-visualization.ts": {"policy-visualization", "policy-visualization-test"},
        }
        for path in (
            "dotfiles/base/.commandcode/AGENTS.md",
            "dotfiles/base/.copilot/copilot-instructions.md",
            "dotfiles/base/.config/devin/AGENTS.md",
            "dotfiles/base/.config/muse/AGENTS.md",
            "dotfiles/base/.config/opencode/AGENTS.md",
            "dotfiles/base/.dsh/AGENTS.md",
            "dotfiles/base/.fx/AGENTS.md",
            "dotfiles/base/.gemini/config/AGENTS.md",
            "dotfiles/base/.pi/agent/AGENTS.md",
        ):
            pins[path] = {"decide", "skills-campaign", "policy-generated", "orchestrate", "instructions"}
        for path, expected in pins.items():
            with self.subTest(path=path):
                selected = set(ids(checks.plan([Change(path)], LINUX, no_shebang)))
                self.assertLessEqual(expected, selected)

    def test_policy_source_changes_select_behavioral_policy_checks(self):
        for path in (
            "tools/pi-subagent-bridge/src/policy.ts",
            "tools/pi-subagent-bridge/src/tier-policy.ts",
        ):
            with self.subTest(path=path):
                selected = set(ids(checks.plan([Change(path)], LINUX, no_shebang)))
                self.assertLessEqual({"policy-generated", "policy-generator"}, selected)

    def test_rename_contributes_old_and_new_paths(self):
        changes = checks.parse_name_status(b"R100\0dotfiles/pk-test.xsh\0dotfiles/zz-new.py\0", b"")
        self.assertEqual([Change("dotfiles/pk-test.xsh", deleted=True), Change("dotfiles/zz-new.py")], changes)
        plan = checks.plan(changes, LINUX, no_shebang)
        self.assertIn("pk", ids(plan))
        self.assertIn("dotfiles/zz-new.py", plan.unmapped)
        ruff = [p.argv for p in plan.checks if p.check.id == "ruff"]
        self.assertEqual([("uvx", checks.RUFF, "check", "dotfiles/zz-new.py")], ruff)

    def test_deletion_selects_area_checks_but_not_per_file_checks(self):
        plan = checks.plan([Change("dotfiles/pk-test.xsh", deleted=True)], LINUX, no_shebang)
        self.assertIn("pk", ids(plan))
        self.assertNotIn("ruff", ids(plan))

    def test_untracked_paths_are_planned(self):
        changes = checks.parse_name_status(b"", b"tools/decide/new.txt\0")
        self.assertEqual([Change("tools/decide/new.txt")], changes)
        self.assertIn("decide", ids(checks.plan(changes, LINUX, no_shebang)))

    def test_unmapped_paths_are_reported(self):
        plan = checks.plan([Change("LICENSE"), Change("tools/sync/sync_doctor.xsh")], LINUX, no_shebang)
        self.assertEqual(("LICENSE",), plan.unmapped)

    def test_lint_alone_does_not_cover_a_python_file(self):
        plan = checks.plan([Change("tools/zz/new.py")], LINUX, no_shebang)
        self.assertLessEqual({"ruff", "ty"}, set(ids(plan)))
        self.assertEqual(("tools/zz/new.py",), plan.unmapped)

    def test_python_sources_and_tests_select_their_behavior_suites(self):
        pins = {
            "tools/usage/src/usage.xsh": "usage",
            "dotfiles/usage-test.xsh": "usage",
            "dotfiles/base/.local/bin/usage": "usage",
            "tools/close-stale-prs/src/close_stale_prs.xsh": "close-stale-prs",
            "dotfiles/close-stale-prs-test.xsh": "close-stale-prs",
            "dotfiles/base/.local/bin/close-stale-prs": "close-stale-prs",
            "tools/sync/checks.py": "sync-checks",
            "tools/sync/test_checks.py": "sync-checks",
            "dotfiles/setup-kache-test.xsh": "setup-kache",
            "tools/pi/tests/test_runtime_profiles.xsh": "pi-runtime-profiles",
        }
        for path, check_id in pins.items():
            plan = checks.plan([Change(path)], LINUX, no_shebang)
            self.assertIn(check_id, ids(plan), path)
            self.assertEqual((), plan.unmapped, path)

    def test_todo_parity_covers_xsh_tool_and_runtime(self):
        for path in ("dotfiles/base/.local/bin/todo", "tools/todo/src/todo.xsh",
                     "tools/todo/tests/fixtures/replay.json", "bootstrap/xsh-run",
                     "bootstrap/xsh-runtime.lock", "tools/sync/sync_json_text.xsh"):
            plan = checks.plan([Change(path)], LINUX, no_shebang)
            parity = next(entry for entry in plan.checks if entry.check.id == "todo")
            self.assertEqual(("sh", "tools/todo/tests/parity.sh"), parity.argv)

    def test_platform_and_command_requirements_mark_checks_unrunnable(self):
        change = [Change("dotfiles/sbx-test.xsh")]
        live = next(p for p in checks.plan(change, LINUX, no_shebang).checks if p.check.id == "sbx-live")
        self.assertEqual("requires darwin", live.skip)
        live = next(p for p in checks.plan(change, DARWIN, no_shebang).checks if p.check.id == "sbx-live")
        self.assertIsNone(live.skip)

    def test_xsh_executor_and_runtime_changes_select_every_xsh_suite(self):
        for path in ("tools/sync/sync_host.xsh", "bootstrap/xsh-runtime.lock", "bootstrap/xsh-library.lock", "bootstrap/xsh-run",
                     "bootstrap/xsh-library-run", "tools/sync/xsh_prepared.py", "tools/sync/test_runtime_driver.xsh"):
            with self.subTest(path=path):
                plan = checks.plan([Change(path)], LINUX, no_shebang)
                self.assertLessEqual(PER_PUSH_XSH | SLOW_XSH, set(ids(plan)))
                self.assertEqual((), plan.unmapped)
                skipped = {p.check.id for p in plan.checks if p.skip}
                self.assertEqual(SLOW_XSH, skipped & (PER_PUSH_XSH | SLOW_XSH))
        fixture = set(ids(checks.plan([Change("tools/sync/test_integration.py")], LINUX, no_shebang)))
        self.assertLessEqual({"sync-integration", "xsh-fleet", "xsh-doctor", "xsh-recovery", "xsh-tools-node"}, fixture)
        self.assertNotIn("xsh-json-text", fixture)

    def test_each_xsh_test_module_selects_its_own_check(self):
        modules = {"test_json_text.xsh": "xsh-json-text", "test_xsh_host.py": "xsh-host", "test_xsh_tools_pi.py": "xsh-tools-pi",
                   "test_links.xsh": "xsh-links", "test_integration.xsh": "xsh-integration", "test_xsh_acquire.py": "xsh-acquire", "test_xsh_concurrency.py": "xsh-concurrency",
                   "test_xsh_bridges.py": "xsh-bridges"}
        for module, check_id in modules.items():
            with self.subTest(module=module):
                self.assertIn(check_id, ids(checks.plan([Change(f"tools/sync/{module}")], LINUX, no_shebang)))
        registered = {Path(arg).stem for check in checks.REGISTRY if check.xsh for arg in check.argv}
        sources = (ROOT / "tools/sync").glob("test_xsh_*.[px][ys]*")
        present = {path.stem for path in sources if path.suffix in {".py", ".xsh"}} - {"test_xsh_tools_journey"}
        self.assertLessEqual(present | {"test_json_text", "test_links", "test_integration"}, registered)

    def test_an_xsh_hosted_test_module_follows_its_launcher_harness_and_recordings(self):
        for path in ("tools/sync/run-xsh.sh", "tools/sync/xsh_prepared.xsh", "tools/sync/test_xsh_capabilities.xsh",
                     "tools/sync/fixtures/update"):
            with self.subTest(path=path):
                selected = ids(checks.plan([Change(path)], LINUX, no_shebang))
                self.assertLessEqual({"xsh-prepared", "xsh-capabilities"}, set(selected))
        argv = next(c.argv for c in checks.REGISTRY if c.id == "xsh-capabilities")
        self.assertEqual(("sh", "tools/sync/run-xsh.sh", "test_xsh_capabilities"), argv)

    def test_a_replayed_module_follows_its_fixtures(self):
        for check_id in sorted(REPLAYED_XSH):
            with self.subTest(check=check_id):
                check = next(c for c in checks.REGISTRY if c.id == check_id)
                module = next(Path(arg).stem for arg in check.argv if Path(arg).stem.startswith("test_"))
                recorded = checks.plan([Change(f"tools/sync/fixtures/{module}/Tests.test_a_case.json")], LINUX, no_shebang)
                self.assertEqual([check_id], [i for i in ids(recorded) if i.startswith("xsh-")])
                self.assertEqual((), recorded.unmapped)

    def test_xsh_checks_are_unrunnable_without_the_runtime_and_slow_ones_never_resolve_it(self):
        asked = []
        offline = Host("linux", ALL, lambda: asked.append(1) or "no network", lambda: False)
        plan = checks.plan([Change("tools/sync/sync_host.xsh")], offline, no_shebang)
        skips = {p.check.id: p.skip for p in plan.checks}
        self.assertEqual("requires the pinned XSH runtime: no network", skips["xsh-host"])
        self.assertEqual('slow; run `TMPDIR="$PWD/.work/tmp" sh bootstrap/buildlib-run -- -P -s tools/sync/test_xsh_bridges.py` before merging', skips["xsh-bridges"])
        self.assertEqual("requires the pinned XSH runtime: no network", skips["xsh-lock"])
        self.assertEqual(len(PER_PUSH_XSH), len(asked))
        self.assertEqual([], [p.check.id for p in checks.plan([Change("tools/decide/new.txt")], offline, no_shebang).checks if p.check.xsh])
        self.assertEqual(len(PER_PUSH_XSH), len(asked))

    def test_per_file_checks_expand_once_per_changed_script(self):
        heads = {
            "dotfiles/base/.local/bin/pk": "#!/bin/sh\n",
            "dotfiles/base/.local/bin/pyshim": "#!/usr/bin/env python3\n",
            ".githooks/pre-push": "#!/bin/sh\n",
            "b/two.sh": "#!/bin/sh\n",
            "tools/x/notes": "plain text\n",
        }
        changes = [Change("a/one.sh"), *(Change(p) for p in heads)]
        plan = checks.plan(changes, LINUX, lambda p: heads.get(p, ""))
        shellcheck = sorted(p.argv for p in plan.checks if p.check.id == "shellcheck")
        self.assertEqual([
            ("shellcheck", "-S", "warning", "-e", "SC3013", "-s", "sh", ".githooks/pre-push"),
            ("shellcheck", "-S", "warning", "-e", "SC3013", "-s", "sh", "a/one.sh"),
            ("shellcheck", "-S", "warning", "-e", "SC3013", "-s", "sh", "b/two.sh"),
            ("shellcheck", "-S", "warning", "-e", "SC3013", "-s", "sh", "dotfiles/base/.local/bin/pk"),
        ], shellcheck)


class SuiteAndDocsTests(unittest.TestCase):
    def test_suite_lists_each_registered_check_once(self):
        self.assertEqual(len(checks.SUITE), len(set(checks.SUITE)))
        self.assertFalse([i for i in checks.SUITE if i not in checks.BY_ID])
        argvs = [checks.BY_ID[i].argv for i in checks.SUITE]
        self.assertEqual(len(argvs), len(set(argvs)))

    def test_python_linters_run_at_the_versions_in_the_pin_file(self):
        pins = dict(line.split() for line in (ROOT / "bootstrap/python-lint.pin").read_text().splitlines())
        self.assertEqual({"ruff", "ty"}, set(pins))
        runners = [check.argv[:2] for check in checks.REGISTRY if check.argv[:1] == ("uvx",)]
        self.assertEqual({("uvx", f"ruff@{pins['ruff']}"), ("uvx", f"ty@{pins['ty']}")}, set(runners))

    def test_lint_script_runs_ruff_at_the_pinned_version(self):
        pins = dict(line.split() for line in (ROOT / "bootstrap/python-lint.pin").read_text().splitlines())
        WORK.mkdir(parents=True, exist_ok=True)
        scratch = Path(tempfile.mkdtemp(dir=WORK, prefix="lint-pin-"))
        try:
            bins = scratch / "bin"
            bins.mkdir()
            log = scratch / "uvx.log"
            (bins / "shellcheck").write_text("#!/bin/sh\nexit 0\n")
            (bins / "uvx").write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" > {log}\n')
            for tool in bins.iterdir():
                tool.chmod(0o755)
            subprocess.run(["sh", "lint"], cwd=ROOT, check=True, env={**os.environ, "PATH": f"{bins}:{os.environ['PATH']}"})
            self.assertTrue(log.read_text().startswith(f"ruff@{pins['ruff']} check --no-cache "))
        finally:
            shutil.rmtree(scratch)

    def test_make_test_runs_the_suite_and_nothing_else(self):
        lines = (ROOT / "Makefile").read_text().splitlines()
        recipe = []
        for line in lines[lines.index(next(line for line in lines if line.startswith("test:"))) + 1:]:
            if not line.startswith("\t"):
                break
            recipe.append(line.strip())
        self.assertEqual(["@sh sync check"], recipe)

    def test_pull_request_ci_runs_the_checks_for_the_changed_files(self):
        workflow = (ROOT / ".github/workflows/ci.yml").read_text()
        ubuntu = workflow[workflow.index("\n  ubuntu:"):workflow.index("\n  macos:")]
        step = ubuntu[ubuntu.index("- name: Run checks for the files this pull request changes"):]
        step = step[:step.index("\n      - name:", 1)] if "\n      - name:" in step[1:] else step
        self.assertIn("if: github.event_name == 'pull_request'", step)
        self.assertIn("sh sync check --changed --base HEAD^1", step)
        self.assertIn("fetch-depth: 2", ubuntu)

    def test_a_dsh_launcher_change_selects_the_dsh_check(self):
        plan = checks.plan([Change("dotfiles/base/.local/bin/dsh")], LINUX, no_shebang)
        self.assertIn("dsh", ids(plan))
        self.assertNotIn("dsh", checks.SUITE)

    def test_registry_ids_are_unique_and_suite_entries_exist(self):
        self.assertEqual(len(checks.REGISTRY), len(checks.BY_ID))
        self.assertFalse([i for i in checks.SUITE if checks.BY_ID[i].per_file])
        self.assertFalse([i for i in checks.SUITE if checks.BY_ID[i].slow])
        self.assertEqual(PER_PUSH_XSH, {i for i in checks.SUITE if checks.BY_ID[i].xsh})
        self.assertEqual(SLOW_XSH, {check.id for check in checks.REGISTRY if check.slow})

    def test_suite_skips_xsh_checks_without_the_runtime_and_runs_the_rest(self):
        area = Area("fake")
        fakes = (Check("fake-xsh", (area,), ("sh", "-c", "exit 3"), (), xsh=True), Check("fake", (area,), ("true",), ()))
        output = io.StringIO()
        with mock.patch.object(checks, "SUITE", ("fake-xsh", "fake")), mock.patch.dict(checks.BY_ID, {c.id: c for c in fakes}), \
                mock.patch.object(checks.xsh_prepared, "unavailable", return_value="no network"), contextlib.redirect_stdout(output):
            self.assertEqual(0, checks.run_suite(ROOT))
        self.assertEqual("skipped fake-xsh: requires the pinned XSH runtime: no network\n", output.getvalue())

    def test_suite_runs_every_check_after_a_failure_and_summarises_durations(self):
        area = Area("fake")
        WORK.mkdir(parents=True, exist_ok=True)
        marker = Path(tempfile.mkdtemp(dir=WORK, prefix="suite-after-failure-")) / "ran"
        fakes = (Check("fake-bad", (area,), ("sh", "-c", "exit 3"), ()),
                 Check("fake-after", (area,), ("sh", "-c", f"touch {marker}"), ()),
                 Check("fake-last", (area,), ("true",), ()))
        output, errors = io.StringIO(), io.StringIO()
        try:
            with mock.patch.object(checks, "SUITE", tuple(c.id for c in fakes)), mock.patch.dict(checks.BY_ID, {c.id: c for c in fakes}), \
                    contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
                self.assertEqual(1, checks.run_suite(ROOT))
            self.assertTrue(marker.exists())
        finally:
            shutil.rmtree(marker.parent)
        lines = errors.getvalue().splitlines()
        summary = lines[lines.index("suite summary:") + 1:]
        self.assertEqual(["  fake-bad: exit 3", "  fake-after: exit 0", "  fake-last: exit 0", "suite failed: fake-bad"],
                         [line.split(" (")[0] for line in summary])
        for line in summary[:3]:
            self.assertRegex(line, r"\(\d+\.\d{2}s\)$")
        self.assertIn("check failed: fake-bad: ", errors.getvalue())

    def run_fake_suite(self, scripts, jobs):
        area = Area("fake")
        fakes = tuple(Check(name, (area,), ("sh", "-c", script), ()) for name, script in scripts.items())
        output, errors = io.StringIO(), io.StringIO()
        with mock.patch.object(checks, "SUITE", tuple(scripts)), mock.patch.dict(checks.BY_ID, {c.id: c for c in fakes}), \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            code = checks.run_suite(ROOT, jobs)
        return code, output.getvalue(), errors.getvalue()

    def test_suite_runs_independent_checks_concurrently(self):
        WORK.mkdir(parents=True, exist_ok=True)
        scratch = Path(tempfile.mkdtemp(dir=WORK, prefix="suite-concurrent-"))
        try:
            def meet(mine, other):
                return (f"touch {scratch}/{mine}; i=0; while [ ! -e {scratch}/{other} ] && [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done; "
                        f"test -e {scratch}/{other}")

            code, _, errors = self.run_fake_suite({"fake-a": meet("a", "b"), "fake-b": meet("b", "c"), "fake-c": meet("c", "a")}, 3)
        finally:
            shutil.rmtree(scratch)
        self.assertEqual(0, code, errors)

    def test_suite_job_limit_bounds_concurrency(self):
        WORK.mkdir(parents=True, exist_ok=True)
        scratch = Path(tempfile.mkdtemp(dir=WORK, prefix="suite-bounded-"))
        try:
            def alone(name):
                return (f"mkdir {scratch}/{name}; sleep 0.2; test \"$(ls {scratch} | wc -l | tr -d ' ')\" = 1; status=$?; "
                        f"rmdir {scratch}/{name}; exit $status")

            code, _, errors = self.run_fake_suite({f"fake-{n}": alone(n) for n in "abc"}, 1)
        finally:
            shutil.rmtree(scratch)
        self.assertEqual(0, code, errors)

    def test_suite_keeps_each_checks_output_together_and_summarises_in_suite_order(self):
        def lines(name):
            return f"for n in 1 2 3; do echo {name}$n; sleep 0.05; done"

        code, output, errors = self.run_fake_suite({"fake-slow": "sleep 0.5; " + lines("s"), "fake-fast": lines("f")}, 2)
        self.assertEqual(0, code)
        self.assertIn("== fake-slow\ns1\ns2\ns3\n", output)
        self.assertIn("== fake-fast\nf1\nf2\nf3\n", output)
        self.assertLess(output.index("== fake-fast"), output.index("== fake-slow"))
        summary = errors.splitlines()
        self.assertEqual(["  fake-slow: exit 0", "  fake-fast: exit 0"], [line.split(" (")[0] for line in summary[summary.index("suite summary:") + 1:]])

    def test_suite_job_count_comes_from_the_environment_or_the_cpu_count(self):
        with mock.patch.dict(os.environ, {"SYNC_CHECK_JOBS": "3"}):
            self.assertEqual(3, checks.suite_jobs())
        with mock.patch.dict(os.environ, {"SYNC_CHECK_JOBS": ""}), mock.patch("os.cpu_count", return_value=7):
            self.assertEqual(7, checks.suite_jobs())
        for bad in ("0", "-1", "two", "1.5"):
            with mock.patch.dict(os.environ, {"SYNC_CHECK_JOBS": bad}), self.assertRaises(SystemExit):
                checks.suite_jobs()

    def test_docs_render_is_deterministic_and_check_detects_drift(self):
        WORK.mkdir(parents=True, exist_ok=True)
        root = Path(tempfile.mkdtemp(dir=WORK, prefix="checks-docs-"))
        try:
            doc = root / checks.DOC
            doc.parent.mkdir(parents=True)
            doc.write_text("intro\n\n<!-- checks:begin -->\nstale\n<!-- checks:end -->\n\noutro\n")
            self.assertEqual(1, checks.docs(root, check_only=True))
            self.assertIn("stale", doc.read_text())
            self.assertEqual(0, checks.docs(root, check_only=False))
            first = doc.read_text()
            self.assertTrue(first.startswith("intro\n") and first.endswith("\noutro\n"))
            self.assertEqual(0, checks.docs(root, check_only=True))
            self.assertEqual(first, checks.render_doc(first))
        finally:
            shutil.rmtree(root)

    def test_docs_reject_missing_or_duplicate_markers(self):
        with self.assertRaises(ValueError):
            checks.render_doc("no markers")
        with self.assertRaises(ValueError):
            checks.render_doc("<!-- checks:begin --><!-- checks:end --><!-- checks:begin --><!-- checks:end -->")

    def test_repository_docs_are_current(self):
        self.assertEqual(0, checks.docs(ROOT, check_only=True))


class RunnerTests(unittest.TestCase):
    def setUp(self):
        WORK.mkdir(parents=True, exist_ok=True)
        self.root = Path(tempfile.mkdtemp(dir=WORK, prefix="checks-run-"))
        for args in (["init", "-q"], ["config", "user.email", "t@example.invalid"], ["config", "user.name", "t"]):
            subprocess.run(["git", *args], cwd=self.root, check=True)
        (self.root / "a.txt").write_text("one\n")
        subprocess.run(["git", "add", "a.txt"], cwd=self.root, check=True)
        subprocess.run(["git", "commit", "-qm", "init"], cwd=self.root, check=True)

    def tearDown(self):
        shutil.rmtree(self.root)

    def test_results_record_exit_code_head_and_tree_fingerprint(self):
        area = Area("fake")
        ok = Check("ok", (area,), ("true",), ("a.txt",))
        bad = Check("bad", (area,), ("sh", "-c", "echo boom; exit 3"), ("a.txt",))
        first = checks.execute(self.root, ok, ok.argv)
        failed = checks.execute(self.root, bad, bad.argv)
        self.assertEqual(0, first["exit_code"])
        self.assertEqual(3, failed["exit_code"])
        self.assertEqual("boom\n", failed["output_tail"])
        head = subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.root, check=True, capture_output=True, text=True).stdout.strip()
        self.assertEqual(head, first["head"])
        self.assertEqual(first["tree_fingerprint"], failed["tree_fingerprint"])
        (self.root / "a.txt").write_text("two\n")
        self.assertNotEqual(first["tree_fingerprint"], checks.execute(self.root, ok, ok.argv)["tree_fingerprint"])
        self.assertNotIn("passed", first)

    def test_changed_reads_staged_unstaged_untracked_and_base_commits(self):
        (self.root / "b.txt").write_text("b\n")
        subprocess.run(["git", "add", "b.txt"], cwd=self.root, check=True)
        subprocess.run(["git", "commit", "-qm", "b"], cwd=self.root, check=True)
        (self.root / "a.txt").write_text("changed\n")
        (self.root / "c.txt").write_text("staged\n")
        subprocess.run(["git", "add", "c.txt"], cwd=self.root, check=True)
        (self.root / "d.txt").write_text("untracked\n")
        subprocess.run(["git", "mv", "b.txt", "e.txt"], cwd=self.root, check=True)
        working = sorted(checks.changed(self.root, ()), key=lambda c: c.path)
        self.assertEqual([
            Change("a.txt"), Change("b.txt", deleted=True), Change("c.txt"), Change("d.txt"), Change("e.txt"),
        ], working)
        since = {c.path for c in checks.changed(self.root, ("HEAD~1",))}
        self.assertEqual({"a.txt", "b.txt", "c.txt", "d.txt", "e.txt"}, since)

    def test_changed_from_several_bases_keeps_paths_that_differ_from_all(self):
        def commit(name: str, text: str) -> str:
            (self.root / name).write_text(text)
            subprocess.run(["git", "add", name], cwd=self.root, check=True)
            subprocess.run(["git", "commit", "-qm", name], cwd=self.root, check=True)
            return subprocess.run(["git", "rev-parse", "HEAD"], cwd=self.root, check=True, capture_output=True, text=True).stdout.strip()
        subprocess.run(["git", "checkout", "-qb", "lane"], cwd=self.root, check=True)
        lane = commit("l.txt", "lane\n")
        subprocess.run(["git", "checkout", "-q", "-"], cwd=self.root, check=True)
        main = commit("m.txt", "main\n")
        subprocess.run(["git", "checkout", "-q", "lane"], cwd=self.root, check=True)
        subprocess.run(["git", "merge", "-q", "--no-edit", main], cwd=self.root, check=True)
        self.assertEqual([], checks.changed(self.root, (lane, main)))
        commit("a.txt", "lane edit\n")
        self.assertEqual([Change("a.txt")], checks.changed(self.root, (lane, main)))
        self.assertEqual({"a.txt", "m.txt"}, {c.path for c in checks.changed(self.root, (lane,))})

    def test_changed_reuses_a_pass_on_the_same_tree_and_reruns_failures(self):
        log = Path(tempfile.mkdtemp(dir=WORK, prefix="checks-log-")) / "log"
        self.addCleanup(shutil.rmtree, log.parent)
        area = Area("fake")
        registry = (Check("ok", (area,), ("sh", "-c", f"echo ok >> {log}"), ("a.txt",)),
                    Check("bad", (area,), ("sh", "-c", f"echo bad >> {log}; exit 1"), ("a.txt",)))
        (self.root / "a.txt").write_text("two\n")
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(1, checks.run_changed(self.root, (), False, registry, jobs=1))
            self.assertEqual(1, checks.run_changed(self.root, (), False, registry, jobs=1))
        self.assertEqual(["ok", "bad", "bad"], log.read_text().split())
        self.assertIn("ok: exit 0 (passed on this tree before)", out.getvalue())
        (self.root / "a.txt").write_text("three\n")
        with contextlib.redirect_stdout(io.StringIO()):
            checks.run_changed(self.root, (), False, registry, jobs=1)
        self.assertEqual(["ok", "bad", "bad", "ok", "bad"], log.read_text().split())

    def test_changed_runs_independent_checks_at_the_same_time(self):
        meet = Path(tempfile.mkdtemp(dir=WORK, prefix="checks-meet-"))
        self.addCleanup(shutil.rmtree, meet)
        area = Area("fake")
        def waits_for(mine: str, other: str) -> Check:
            script = f"touch {meet}/{mine}; i=0; while [ ! -e {meet}/{other} ]; do i=$((i + 1)); [ $i -gt 100 ] && exit 1; sleep 0.1; done"
            return Check(mine, (area,), ("sh", "-c", script), ("a.txt",))
        registry = (waits_for("one", "two"), waits_for("two", "one"))
        (self.root / "a.txt").write_text("two\n")
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(0, checks.run_changed(self.root, (), False, registry, jobs=2))
        self.assertEqual(["one: exit 0", "two: exit 0"], out.getvalue().splitlines())

    def test_changed_reports_progress_on_stderr_as_checks_finish(self):
        area = Area("fake")
        registry = (Check("one", (area,), ("true",), ("a.txt",)),
                    Check("two", (area,), ("true",), ("a.txt",)))
        (self.root / "a.txt").write_text("two\n")
        err = io.StringIO()
        with contextlib.redirect_stdout(io.StringIO()) as out, contextlib.redirect_stderr(err):
            self.assertEqual(0, checks.run_changed(self.root, (), False, registry, jobs=2))
        self.assertEqual(["one: exit 0", "two: exit 0"], out.getvalue().splitlines())
        lines = err.getvalue().splitlines()
        self.assertEqual("checks: running 2 of 2 checks with 2 workers", lines[0])
        progress = [line for line in lines[1:] if line.startswith("checks: [")]
        self.assertEqual(2, len(progress))
        self.assertEqual([1, 2], sorted(int(line.split("[", 1)[1].split("/", 1)[0]) for line in progress))
        self.assertTrue(any("one: exit 0" in line for line in progress))
        self.assertTrue(any("two: exit 0" in line for line in progress))

    def test_cancelled_staged_change_is_planned_and_reported(self):
        path = self.root / "sample.py"
        path.write_text("original\n")
        subprocess.run(["git", "add", "sample.py"], cwd=self.root, check=True)
        subprocess.run(["git", "commit", "-qm", "sample"], cwd=self.root, check=True)
        path.write_text("staged\n")
        subprocess.run(["git", "add", "sample.py"], cwd=self.root, check=True)
        path.write_text("original\n")
        self.assertIn(Change("sample.py"), checks.changed(self.root, ()))
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            checks.show_plan(self.root, (), True)
        self.assertEqual(["sample.py"], json.loads(output.getvalue())["index_differs"])
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            checks.show_plan(self.root, (), False)
        self.assertIn("index differs from working tree: sample.py", output.getvalue())

    def test_staged_rename_and_cancelled_unstaged_edit_are_selected(self):
        subprocess.run(["git", "mv", "a.txt", "renamed.txt"], cwd=self.root, check=True)
        (self.root / "edit.py").write_text("original\n")
        subprocess.run(["git", "add", "edit.py"], cwd=self.root, check=True)
        subprocess.run(["git", "commit", "-qm", "rename and file"], cwd=self.root, check=True)
        subprocess.run(["git", "mv", "renamed.txt", "new.txt"], cwd=self.root, check=True)
        (self.root / "edit.py").write_text("staged\n")
        subprocess.run(["git", "add", "edit.py"], cwd=self.root, check=True)
        (self.root / "edit.py").write_text("original\n")
        self.assertEqual({Change("renamed.txt", deleted=True), Change("new.txt"), Change("edit.py")},
                         set(checks.changed(self.root, ())))

    def test_fingerprint_tracks_untracked_bytes_but_not_ignored_bytes(self):
        (self.root / ".gitignore").write_text("ignored.txt\n")
        path = self.root / "new.py"
        path.write_text("raise SystemExit(0)\n")
        first = checks.fingerprint(self.root)
        (self.root / "ignored.txt").write_text("ignored one\n")
        self.assertEqual(first, checks.fingerprint(self.root))
        path.write_text("raise SystemExit(9)\n")
        self.assertNotEqual(first, checks.fingerprint(self.root))
        second = checks.fingerprint(self.root)
        (self.root / "ignored.txt").write_text("ignored two\n")
        self.assertEqual(second, checks.fingerprint(self.root))

    def test_fingerprint_tracks_index_when_worktree_is_restored(self):
        (self.root / "a.txt").write_text("staged\n")
        subprocess.run(["git", "add", "a.txt"], cwd=self.root, check=True)
        (self.root / "a.txt").write_text("one\n")
        first = checks.fingerprint(self.root)
        subprocess.run(["git", "reset", "-q", "HEAD", "--", "a.txt"], cwd=self.root, check=True)
        (self.root / "a.txt").write_text("other\n")
        subprocess.run(["git", "add", "a.txt"], cwd=self.root, check=True)
        (self.root / "a.txt").write_text("one\n")
        self.assertNotEqual(first, checks.fingerprint(self.root))

    def test_plan_json_shape(self):
        out = json.loads(json.dumps(checks.plan_json(checks.plan([Change("tools/sync/sync_doctor.xsh"), Change("LICENSE")], LINUX, no_shebang))))
        self.assertEqual(["LICENSE"], out["unmapped"])
        doctor = next(c for c in out["checks"] if c["id"] == "xsh-doctor")
        self.assertEqual({"id", "argv", "cwd", "why", "runnable", "skip_reason"}, set(doctor))



class BuildlibTypesTests(unittest.TestCase):
    def setUp(self):
        base = ROOT / ".work/tmp"
        base.mkdir(parents=True, exist_ok=True)
        self.root = Path(tempfile.mkdtemp(dir=base))
        self.addCleanup(shutil.rmtree, self.root)

    def wheel(self, name: str, source: str) -> Path:
        path = self.root / name
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr("buildlib/__init__.py", "")
            archive.writestr("buildlib/dag.py", source)
        return path

    def test_unpacked_wheel_is_selected_reused_and_replaced(self):
        old = self.wheel("old.whl", "VERSION = 1\n")
        first = checks.unpack_wheel(old, self.root)
        link = self.root / checks.BUILDLIB_TYPES
        self.assertEqual((link / "buildlib/dag.py").read_text(), "VERSION = 1\n")
        marker = first / "buildlib/marker"
        marker.write_text("kept")
        self.assertEqual(checks.unpack_wheel(old, self.root), first)
        self.assertEqual(marker.read_text(), "kept")
        second = checks.unpack_wheel(self.wheel("new.whl", "VERSION = 2\n"), self.root)
        self.assertNotEqual(second, first)
        self.assertEqual((link / "buildlib/dag.py").read_text(), "VERSION = 2\n")
        self.assertEqual((first / "buildlib/dag.py").read_text(), "VERSION = 1\n")
        self.assertEqual(sorted(p.name for p in (self.root / ".work/buildlib-wheels").iterdir()),
                         sorted([first.name, second.name]))

if __name__ == "__main__":
    unittest.main()
