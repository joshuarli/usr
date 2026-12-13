#!/usr/bin/env python3
import contextlib
import importlib.util
import io
import plistlib
import subprocess
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("macos_lean", Path(__file__).with_name("lean.py"))
assert spec is not None
lean = importlib.util.module_from_spec(spec)
assert spec.loader is not None
sys.modules[spec.name] = lean
spec.loader.exec_module(lean)


class ManagedPreferenceTests(unittest.TestCase):
    def test_every_managed_default_is_reverted_and_described(self):
        for title, specs in lean.USER_DEFAULTS.items():
            with self.subTest(title=title):
                reverted = set(lean.USER_DEFAULTS_REVERT[title])
                self.assertEqual({(s.domain, s.key) for s in specs}, reverted)
                self.assertIn(title, lean.USER_DEFAULTS_PREVIEW)
                self.assertIn(title, lean.USER_DEFAULTS_DONE)


class CommandFailureTests(unittest.TestCase):
    def run_sudo(self, argv, *, check):
        return subprocess.run(argv, capture_output=True, text=True, check=check)

    def sudo_worker(self):
        return SimpleNamespace(run=self.run_sudo)

    def failed_command(self, argv, **kwargs):
        result = subprocess.CompletedProcess(argv, 7, "", "permission denied")
        if kwargs.get("check"):
            result.check_returncode()
        return result

    def test_requested_mutations_abort_before_success(self):
        operations = (
            (lean.apply_spotlight_tmutil, "Indexing disabled", "Spotlight indexing re-enabled"),
            (lean.apply_pmset, "Power Nap, TCP keepalive", "pmset battery defaults restored"),
            (lean.apply_ipv6, "IPv6 disabled", "IPv6 restored"),
            (lean.apply_logging, "Unified logging disabled", "Unified logging restored"),
        )
        for operation, apply_success, revert_success in operations:
            for mode, success in (("apply", apply_success), ("revert", revert_success)):
                step = "mutation %s %s aborts before success" % (operation.__name__, mode)
                state = lean.State(mode, 501, "27.0", "Golden Gate", "27")
                output = io.StringIO()
                with patch.object(lean, "sudo_worker", self.sudo_worker()), \
                        patch.object(lean.subprocess, "run", side_effect=self.failed_command), \
                        patch.object(lean, "list_network_services", return_value=["Wi-Fi"]), \
                        contextlib.redirect_stdout(output):
                    with self.assertRaises(subprocess.CalledProcessError, msg=step) as caught:
                        operation(state)
                self.assertEqual(caught.exception.returncode, 7, step)
                self.assertEqual(caught.exception.stderr, "permission denied", step)
                self.assertNotIn(success, output.getvalue(), step)

    def test_missing_mutation_executable_raises(self):
        with patch.object(lean, "sudo_worker", self.sudo_worker()), \
                patch.object(lean.subprocess, "run", side_effect=FileNotFoundError("missing tool")):
            with self.assertRaises(FileNotFoundError):
                lean.run(["mdutil", "-a", "-i", "off"], sudo=True)

    def test_failed_preferences_and_service_mutations_do_not_count_as_applied(self):
        for mode in ("apply", "revert"):
            for domain in ("user", "system"):
                step = "failed %s %s mutation counts nothing as applied" % (mode, domain)
                state = lean.State(mode, 501, "27.0", "Golden Gate", "27")
                state.real_labels.add("com.apple.example")
                with patch.object(lean, "sudo_worker", self.sudo_worker()), \
                        patch.object(lean.subprocess, "run", side_effect=self.failed_command), \
                        contextlib.redirect_stdout(io.StringIO()):
                    with self.assertRaises(subprocess.CalledProcessError, msg=step):
                        if domain == "user":
                            lean.disable_user(state, "com.apple.example")
                        else:
                            lean.disable_system(state, "com.apple.example")
                            lean.flush_system(state)
                self.assertEqual(state.n_applied, 0, step)
                self.assertEqual(state.disabled_user, set(), step)
                self.assertEqual(state.disabled_system, set(), step)
        with patch.object(lean, "sudo_worker", self.sudo_worker()), \
                patch.object(lean.subprocess, "run", side_effect=self.failed_command):
            with self.assertRaises(subprocess.CalledProcessError):
                lean.ensure_default(lean.MDNS_DEFAULT)
            with self.assertRaises(subprocess.CalledProcessError):
                lean.defaults_delete("example", "key")

    def test_failed_service_discovery_does_not_report_empty_network(self):
        with patch.object(lean.subprocess, "run", side_effect=self.failed_command):
            with self.assertRaises(subprocess.CalledProcessError):
                lean.list_network_services()

    def test_defaults_delete_already_absent_key_is_unchanged(self):
        exported = subprocess.CompletedProcess(["defaults", "export", "example", "-"], 0,
                                               plistlib.dumps({}).decode(), "")
        with patch.object(lean, "run", return_value=exported) as command:
            lean.defaults_delete("example", "MissingKey", sudo=True)
        command.assert_called_once_with(["defaults", "export", "example", "-"], sudo=True)

    def test_defaults_delete_existing_key_propagates_delete_failure(self):
        exported = subprocess.CompletedProcess(["defaults", "export", "example", "-"], 0,
                                               plistlib.dumps({"ExistingKey": True}).decode(), "")
        failure = subprocess.CalledProcessError(1, ["defaults", "delete", "example", "ExistingKey"],
                                               stderr="permission denied")
        with patch.object(lean, "run", side_effect=[exported, failure]) as command:
            with self.assertRaises(subprocess.CalledProcessError) as caught:
                lean.defaults_delete("example", "ExistingKey")
        self.assertIs(caught.exception, failure)
        self.assertEqual(command.call_args.args[0], ["defaults", "delete", "example", "ExistingKey"])

    def test_expected_unsuccessful_probes_return_status(self):
        with patch.object(lean, "sudo_worker", self.sudo_worker()), \
                patch.object(lean.subprocess, "run", side_effect=self.failed_command):
            self.assertIsNone(lean.defaults_read(lean.MDNS_DEFAULT))
            self.assertEqual(lean.sw_vers("buildVersion"), "unknown")
            self.assertEqual(lean.run(["pgrep", "-x", "Dock"], check=False).returncode, 7)

    def test_performance_defaults_attempt_every_preference(self):
        values = [True] + [False] * (len(lean.PERFORMANCE_DEFAULTS) - 1)
        state = lean.State("apply", 501, "27.0", "Golden Gate", "27")
        with patch.object(lean, "ensure_default", side_effect=values) as ensure_default, \
                patch.object(lean, "run") as run, \
                contextlib.redirect_stdout(io.StringIO()):
            lean.apply_performance_defaults(state)
        self.assertEqual(ensure_default.call_count, len(lean.PERFORMANCE_DEFAULTS))
        run.assert_called_once_with(["killall", "Dock"])

    def test_failed_cli_command_reports_failure_and_stops_keepalive(self):
        output, errors = io.StringIO(), io.StringIO()
        failure = subprocess.CalledProcessError(7, ["sudo", "mdutil"], stderr="permission denied")
        with patch.object(lean, "sw_vers", return_value="27.0"), \
                patch.object(lean, "build_label_index", return_value=set()), \
                patch.object(lean, "load_disabled_state"), \
                patch.object(lean, "DISABLE_SECTIONS", []), \
                patch.object(lean, "SudoWorker") as worker, \
                patch.object(lean, "apply_spotlight_tmutil", side_effect=failure), \
                patch.object(lean, "print_summary") as summary, \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            self.assertEqual(lean.main([]), 1)
        worker.return_value.stop.assert_called_once()
        summary.assert_not_called()
        self.assertIn("mdutil", errors.getvalue())
        self.assertIn("permission denied", errors.getvalue())

    def test_failed_preserved_service_verification_returns_failure(self):
        check = lean.PreserveCheck("com.apple.example", "Example", "user")
        output, errors = io.StringIO(), io.StringIO()
        with patch.object(lean, "sw_vers", side_effect=["15.0", "build"]), \
                patch.object(lean, "build_label_index", return_value={check.label}), \
                patch.object(lean, "load_disabled_state"), \
                patch.object(lean, "DISABLE_SECTIONS", []), \
                patch.object(lean, "PRESERVE_SECTIONS", [("Preserved", [check])]), \
                patch.object(lean, "run", return_value=subprocess.CompletedProcess(
                    ["launchctl", "print"], 1, "", "")), \
                patch.object(lean, "SudoWorker"), \
                patch.object(lean, "apply_spotlight_tmutil"), \
                patch.object(lean, "apply_user_defaults"), \
                patch.object(lean, "apply_performance_defaults"), \
                patch.object(lean, "apply_pmset"), \
                patch.object(lean, "apply_ipv6"), \
                patch.object(lean, "apply_mdns_captive"), \
                patch.object(lean, "apply_logging"), \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            self.assertEqual(lean.main([]), 1)
        self.assertIn("FAIL Example", output.getvalue())
        self.assertIn("WARNING: 1 preserved service(s) not loaded.", output.getvalue())
        self.assertEqual(errors.getvalue(), "")


class RecordingCommands:
    """Answer each command from a table and record what ran, with its sudo flag."""

    def __init__(self, answers=None):
        self.calls = []
        self.answers = answers or {}

    def __call__(self, argv, *, sudo=False, check=True):
        self.calls.append((tuple(argv), sudo))
        returncode, stdout, stderr = self.answers.get(tuple(argv), (0, "", ""))
        result = subprocess.CompletedProcess(argv, returncode, stdout, stderr)
        if check:
            result.check_returncode()
        return result


class ServiceDecisionTests(unittest.TestCase):
    def state(self, mode, *, real=(), disabled_user=(), disabled_system=()):
        state = lean.State(mode, 501, "27.0", "Golden Gate", "27")
        state.real_labels = set(real)
        state.disabled_user = set(disabled_user)
        state.disabled_system = set(disabled_system)
        return state

    def test_apply_disables_present_user_services_and_stops_their_process(self):
        commands = RecordingCommands({
            ("launchctl", "print", "gui/501/com.apple.live"): (0, "state = running\n\tpid = 4242\n", ""),
            ("launchctl", "print", "gui/501/com.apple.live.too"): (113, "", "Could not find service"),
        })
        state = self.state("apply", real={"com.apple.live", "com.apple.live.too", "com.apple.done",
                                          "com.apple.done.too"},
                           disabled_user={"com.apple.done", "com.apple.done.too"})
        output = io.StringIO()
        with patch.object(lean, "run", commands), patch.object(lean.os, "kill") as kill, \
                contextlib.redirect_stdout(output):
            lean.disable_user(state, "com.apple.gone")
            lean.disable_user(state, "com.apple.done")
            lean.disable_user(state, "com.apple.live")
            lean.disable_user(state, "com.apple.gone.too")
            lean.disable_user(state, "com.apple.done.too")
            lean.disable_user(state, "com.apple.live.too")
        self.assertEqual(commands.calls, [
            (("launchctl", "disable", "gui/501/com.apple.live"), False),
            (("launchctl", "print", "gui/501/com.apple.live"), False),
            (("launchctl", "disable", "gui/501/com.apple.live.too"), False),
            (("launchctl", "print", "gui/501/com.apple.live.too"), False),
        ])
        kill.assert_called_once_with(4242, lean.signal.SIGTERM)
        self.assertEqual((state.n_applied, state.n_unchanged, state.n_skipped), (2, 2, 2))
        self.assertTrue({"com.apple.live", "com.apple.live.too"} <= state.disabled_user)
        self.assertEqual(output.getvalue().splitlines(), [
            "  STALE com.apple.gone (skipped)",
            "  = com.apple.done (already disabled)",
            "  - com.apple.live",
            "  STALE com.apple.gone.too (skipped)",
            "  = com.apple.done.too (already disabled)",
            "  - com.apple.live.too",
        ])

    def test_disabling_a_user_service_without_a_process_kills_nothing(self):
        commands = RecordingCommands({
            ("launchctl", "print", "gui/501/com.apple.idle"): (113, "", "Could not find service"),
        })
        state = self.state("apply", real={"com.apple.idle"})
        with patch.object(lean, "run", commands), patch.object(lean.os, "kill") as kill, \
                contextlib.redirect_stdout(io.StringIO()):
            lean.disable_user(state, "com.apple.idle")
        kill.assert_not_called()
        self.assertEqual(state.n_applied, 1)

    def test_revert_enables_every_listed_service_even_when_stale(self):
        commands = RecordingCommands()
        state = self.state("revert", real={"com.apple.user"})
        with patch.object(lean, "run", commands), contextlib.redirect_stdout(io.StringIO()):
            lean.disable_user(state, "com.apple.user")
            lean.disable_user(state, "com.apple.gone")
            lean.disable_system(state, "com.apple.gone.system")
            lean.flush_system(state)
        self.assertEqual(commands.calls, [
            (("launchctl", "enable", "gui/501/com.apple.user"), False),
            (("launchctl", "enable", "gui/501/com.apple.gone"), False),
            (("launchctl", "enable", "system/com.apple.gone.system"), True),
        ])
        self.assertEqual(state.n_applied, 3)

    def test_preview_modes_run_nothing_and_audit_records_targets(self):
        for mode in ("dry-run", "audit"):
            commands = RecordingCommands()
            state = self.state(mode, real={"com.apple.user"})
            output = io.StringIO()
            with patch.object(lean, "run", commands), contextlib.redirect_stdout(output):
                lean.disable_user(state, "com.apple.user")
                lean.disable_user(state, "com.apple.gone.user")
                lean.disable_system(state, "com.apple.user")
                lean.disable_system(state, "com.apple.gone")
                lean.flush_system(state)
            self.assertEqual(commands.calls, [], mode)
            self.assertEqual(state.pending_system, [], mode)
            stale = "STALE {} (not on Golden Gate 27.0 — would skip)" if mode == "dry-run" else "STALE {}"
            self.assertEqual(output.getvalue().splitlines(), [
                "  com.apple.user", "  " + stale.format("com.apple.gone.user"),
                "  com.apple.user", "  " + stale.format("com.apple.gone"),
            ], mode)
            expected = {"com.apple.user", "com.apple.gone.user", "com.apple.gone"} if mode == "audit" else set()
            self.assertEqual(state.audit_targets, expected, mode)

    def test_system_services_are_disabled_together_then_their_processes_killed(self):
        commands = RecordingCommands({
            ("launchctl", "print", "system/com.apple.a"): (0, "pid = 11\n", ""),
            ("launchctl", "print", "system/com.apple.b"): (0, "pid = 12\n", ""),
            ("launchctl", "print", "system/com.apple.c"): (0, "pid = 13\n", ""),
            ("launchctl", "print", "system/com.apple.idle"): (113, "", "Could not find service"),
            ("kill", "-9", "12"): (1, "", "kill: 12: No such process"),
            ("kill", "-9", "13"): (1, "", "kill: 13: Operation not permitted"),
            ("launchctl", "print", "system/com.apple.d"): (0, "pid = 14\n", ""),
            ("kill", "-9", "14"): (1, "", "kill: 14: Operation not permitted"),
        })
        state = self.state("apply", real={"com.apple.a", "com.apple.b", "com.apple.c", "com.apple.d",
                                          "com.apple.idle", "com.apple.done", "com.apple.done.too"},
                           disabled_system={"com.apple.done", "com.apple.done.too"})
        output = io.StringIO()
        with patch.object(lean, "run", commands), contextlib.redirect_stdout(output):
            for label in ("com.apple.idle", "com.apple.c", "com.apple.a", "com.apple.d", "com.apple.b",
                          "com.apple.done", "com.apple.gone", "com.apple.gone.too", "com.apple.done.too"):
                lean.disable_system(state, label)
            self.assertEqual(commands.calls, [], "disable_system only queues")
            lean.flush_system(state)
        labels = ("com.apple.idle", "com.apple.c", "com.apple.a", "com.apple.d", "com.apple.b")
        self.assertEqual(commands.calls, [
            *((("launchctl", "disable", f"system/{label}"), True) for label in labels),
            (("launchctl", "print", "system/com.apple.idle"), True),
            (("launchctl", "print", "system/com.apple.c"), True),
            (("kill", "-9", "13"), True),
            (("launchctl", "print", "system/com.apple.a"), True),
            (("kill", "-9", "11"), True),
            (("launchctl", "print", "system/com.apple.d"), True),
            (("kill", "-9", "14"), True),
            (("launchctl", "print", "system/com.apple.b"), True),
            (("kill", "-9", "12"), True),
        ])
        self.assertEqual((state.n_applied, state.n_unchanged, state.n_skipped,
                          state.n_kill_denied), (5, 2, 2, 2))
        self.assertEqual(state.pending_system, [])
        self.assertTrue(set(labels) <= state.disabled_system)
        self.assertIn("  ! macOS refused to stop PID 13 for com.apple.c; "
                      "launchd is disabled, but the process remains running", output.getvalue().splitlines())

    def test_unexpected_kill_failure_stops_the_run(self):
        commands = RecordingCommands({
            ("launchctl", "print", "system/com.apple.a"): (0, "pid = 11\n", ""),
            ("kill", "-9", "11"): (2, "", "kill: invalid argument"),
        })
        state = self.state("apply", real={"com.apple.a"})
        with patch.object(lean, "run", commands), contextlib.redirect_stdout(io.StringIO()):
            lean.disable_system(state, "com.apple.a")
            with self.assertRaises(subprocess.CalledProcessError) as caught:
                lean.flush_system(state)
        self.assertEqual(caught.exception.returncode, 2)
        self.assertEqual(state.n_kill_denied, 0)

    def test_preserved_services_are_enabled_and_verified_in_their_own_domain(self):
        user = lean.PreserveCheck("com.apple.user", "User agent", "user")
        system = lean.PreserveCheck("com.apple.system", "System daemon", "system")
        absent = lean.PreserveCheck("com.vendor.absent", "Vendor agent", "user", optional=True)
        missing = lean.PreserveCheck("com.apple.missing", "Missing daemon", "system")
        for mode in ("apply", "revert"):
            failing = "system/com.apple.system" if mode == "apply" else "gui/501/com.apple.user"
            commands = RecordingCommands({
                ("launchctl", "print", failing): (113, "", "not found"),
                ("launchctl", "print", "system/com.apple.missing"): (113, "", "not found"),
            })
            state = self.state(mode, real={"com.apple.user", "com.apple.system", "com.apple.missing"})
            output = io.StringIO()
            with patch.object(lean, "run", commands), contextlib.redirect_stdout(output):
                for check in (user, system, absent, missing):
                    lean.ensure_service(state, check)
            enables = [
                (("launchctl", "enable", "gui/501/com.apple.user"), False),
                (("launchctl", "enable", "system/com.apple.system"), True),
            ] if mode == "apply" else []
            if mode == "apply":
                enables.append((("launchctl", "enable", "system/com.apple.missing"), True))
            self.assertEqual(sorted(commands.calls), sorted([
                *enables,
                (("launchctl", "print", "gui/501/com.apple.user"), False),
                (("launchctl", "print", "system/com.apple.system"), True),
                (("launchctl", "print", "system/com.apple.missing"), True),
            ]), mode)
            self.assertEqual(state.verify_fail, 2, mode)
            expected = [
                "  OK  User agent",
                "  FAIL System daemon — not loaded (com.apple.system)",
            ] if mode == "apply" else [
                "  FAIL User agent — not loaded (com.apple.user)",
                "  OK  System daemon",
            ]
            self.assertEqual(output.getvalue().splitlines(),
                             [*expected, "  --  Vendor agent not installed (com.vendor.absent)",
                              "  FAIL Missing daemon — not loaded (com.apple.missing)"], mode)

    def test_audit_flags_preserve_checks_missing_from_the_os(self):
        state = self.state("audit", real={"com.apple.user"})
        output = io.StringIO()
        with patch.object(lean, "run", RecordingCommands()) as commands, \
                contextlib.redirect_stdout(output):
            lean.ensure_service(state, lean.PreserveCheck("com.apple.user", "User", "user"))
            lean.ensure_service(state, lean.PreserveCheck("com.apple.old", "Old", "system"))
        self.assertEqual(commands.calls, [])
        self.assertEqual(state.audit_preserve, {"com.apple.user", "com.apple.old"})
        self.assertIn("STALE  Old (com.apple.old)", output.getvalue())

    def test_apply_reads_both_disabled_lists_and_other_modes_read_none(self):
        listing = '\tdisabled services = {\n\t\t"com.apple.a" => disabled\n\t\t"com.apple.b" => enabled\n\t}\n'
        commands = RecordingCommands({
            ("launchctl", "print-disabled", "gui/501"): (0, listing, ""),
            ("launchctl", "print-disabled", "system"): (0, '"com.apple.s" => true\n"com.apple.t" => false\n', ""),
        })
        state = self.state("apply")
        with patch.object(lean, "run", commands):
            lean.load_disabled_state(state)
            for mode in ("dry-run", "audit", "revert"):
                lean.load_disabled_state(self.state(mode))
        self.assertEqual(commands.calls, [
            (("launchctl", "print-disabled", "gui/501"), False),
            (("launchctl", "print-disabled", "system"), True),
        ])
        self.assertEqual(state.disabled_user, {"com.apple.a"})
        self.assertEqual(state.disabled_system, {"com.apple.s"})


class AuditAndNetworkTests(unittest.TestCase):
    def test_audit_findings_separate_stale_entries_from_new_candidates(self):
        real = {"com.apple.kept", "com.apple.SiriAgent", "com.apple.Telemetry.x",
                "com.apple.preserved", "com.apple.finder", "com.apple.siri.target"}
        targets = {"com.apple.kept", "com.apple.siri.target", "com.apple.old.target"}
        preserve = {"com.apple.preserved", "com.apple.old.preserve"}
        self.assertEqual(lean.audit_findings(real, targets, preserve), (
            ["com.apple.old.target"],
            ["com.apple.old.preserve"],
            ["com.apple.SiriAgent", "com.apple.Telemetry.x"],
        ))

    def test_ipv6_changes_every_listed_service_except_vpns(self):
        listing = ("An asterisk (*) denotes that a network service is disabled.\n"
                   "Wi-Fi\n* Thunderbolt Bridge\n\nTailscale\nCorp VPN (IKEv2)\n")
        for mode, flag in (("apply", "-setv6off"), ("revert", "-setv6automatic")):
            commands = RecordingCommands({
                ("networksetup", "-listallnetworkservices"): (0, listing, ""),
            })
            state = lean.State(mode, 501, "27.0", "Golden Gate", "27")
            with patch.object(lean, "run", commands), contextlib.redirect_stdout(io.StringIO()):
                lean.apply_ipv6(state)
            self.assertEqual(commands.calls[1:], [
                (("networksetup", flag, "Wi-Fi"), True),
                (("networksetup", flag, "Thunderbolt Bridge"), True),
            ], mode)


class SudoWorkerProtocolTests(unittest.TestCase):
    def test_worker_round_trips_results_failures_and_missing_executables(self):
        worker = lean.SudoWorker()
        worker.process = subprocess.Popen(
            [sys.executable, "-I", str(Path(__file__).with_name("lean.py")), "--sudo-worker"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        try:
            result = worker.run(["sh", "-c", "printf out; printf err >&2; exit 3"], check=False)
            self.assertEqual((result.returncode, result.stdout, result.stderr), (3, "out", "err"))
            with self.assertRaises(subprocess.CalledProcessError) as caught:
                worker.run(["sh", "-c", "exit 4"], check=True)
            self.assertEqual(caught.exception.returncode, 4)
            missing = worker.run(["/nonexistent/f5-tool"], check=False)
            self.assertEqual((missing.returncode, missing.stdout), (127, ""))
            self.assertIn("/nonexistent/f5-tool", missing.stderr)
            with self.assertRaises(FileNotFoundError):
                worker.run(["/nonexistent/f5-tool"], check=True)
            self.assertEqual(worker.run(["sh", "-c", "printf ok"], check=True).stdout, "ok")
        finally:
            worker.stop()
        self.assertIsNone(worker.process)
        with self.assertRaisesRegex(RuntimeError, "not running"):
            worker.run(["true"], check=False)


class PreferenceWriteTests(unittest.TestCase):
    def test_defaults_are_written_only_when_they_differ(self):
        user = lean.DefaultSpec("com.example", "Enabled", "0", "-bool", "false")
        system = lean.DefaultSpec("/Library/Preferences/x.plist", "Active", "1", "-bool", "YES", system=True)
        commands = RecordingCommands({
            ("defaults", "read", "com.example", "Enabled"): (0, "0\n", ""),
            ("defaults", "read", "/Library/Preferences/x.plist", "Active"): (0, "0\n", ""),
        })
        with patch.object(lean, "run", commands):
            self.assertFalse(lean.ensure_default(user))
            self.assertTrue(lean.ensure_default(system))
        self.assertEqual(commands.calls, [
            (("defaults", "read", "com.example", "Enabled"), False),
            (("defaults", "read", "/Library/Preferences/x.plist", "Active"), True),
            (("defaults", "write", "/Library/Preferences/x.plist", "Active", "-bool", "YES"), True),
        ])

    def test_unreadable_default_counts_as_unset(self):
        spec = lean.DefaultSpec("com.example", "Enabled", "0", "-bool", "false")
        commands = RecordingCommands({("defaults", "read", "com.example", "Enabled"): (1, "", "does not exist")})
        with patch.object(lean, "run", commands):
            self.assertIsNone(lean.defaults_read(spec))
            self.assertTrue(lean.ensure_default(spec))
        self.assertEqual(commands.calls[-1],
                         (("defaults", "write", "com.example", "Enabled", "-bool", "false"), False))

    def test_mdns_responder_restarts_only_when_its_preference_changes(self):
        for current, restarted in (("0", True), ("1", False)):
            commands = RecordingCommands({
                ("defaults", "read", lean.MDNS_DEFAULT.domain, lean.MDNS_DEFAULT.key): (0, current, ""),
                ("defaults", "read", lean.CAPTIVE_DEFAULT.domain, lean.CAPTIVE_DEFAULT.key): (0, "0", ""),
            })
            state = lean.State("apply", 501, "27.0", "Golden Gate", "27")
            with patch.object(lean, "run", commands), contextlib.redirect_stdout(io.StringIO()):
                lean.apply_mdns_captive(state)
            self.assertEqual((("killall", "mDNSResponder"), True) in commands.calls, restarted, current)
            self.assertFalse(any(argv[1] == "write" and argv[2] == lean.CAPTIVE_DEFAULT.domain
                                 for argv, _ in commands.calls), current)

    def test_mdns_and_captive_revert_delete_their_keys_as_root(self):
        exported = plistlib.dumps({"NoMulticastAdvertisements": True, "Active": False}).decode()
        commands = RecordingCommands({
            ("defaults", "export", lean.MDNS_DEFAULT.domain, "-"): (0, exported, ""),
            ("defaults", "export", lean.CAPTIVE_DEFAULT.domain, "-"): (0, exported, ""),
        })
        state = lean.State("revert", 501, "27.0", "Golden Gate", "27")
        with patch.object(lean, "run", commands), contextlib.redirect_stdout(io.StringIO()):
            lean.apply_mdns_captive(state)
        self.assertEqual([call for call in commands.calls if call[0][1] != "export"], [
            (("defaults", "delete", lean.MDNS_DEFAULT.domain, "NoMulticastAdvertisements"), True),
            (("killall", "mDNSResponder"), True),
            (("defaults", "delete", lean.CAPTIVE_DEFAULT.domain, "Active"), True),
        ])

    def test_revert_resets_every_power_setting_that_apply_changes(self):
        self.assertEqual({(scope, key) for scope, key, _ in lean.PMSET_APPLY},
                         {(scope, key) for scope, key, _ in lean.PMSET_REVERT})
        for mode, table in (("apply", lean.PMSET_APPLY), ("revert", lean.PMSET_REVERT)):
            commands = RecordingCommands()
            state = lean.State(mode, 501, "27.0", "Golden Gate", "27")
            with patch.object(lean, "run", commands), contextlib.redirect_stdout(io.StringIO()):
                lean.apply_pmset(state)
            expected = [(("pmset", *row), True) for row in table]
            if mode == "apply":
                expected.append((("rm", "-f", "/private/var/vm/sleepimage"), True))
            self.assertEqual(commands.calls, expected, mode)

    def test_user_preferences_are_restored_in_the_user_domain_not_as_root(self):
        empty = plistlib.dumps({}).decode()
        answers = {("defaults", "export", domain, "-"): (0, empty, "")
                   for pairs in lean.USER_DEFAULTS_REVERT.values() for domain, _ in pairs}
        answers[("defaults", "export", "com.apple.commerce", "-")] = (
            0, plistlib.dumps({"AutoUpdate": False}).decode(), "")
        commands = RecordingCommands(answers)
        state = lean.State("revert", 501, "27.0", "Golden Gate", "27")
        with patch.object(lean, "run", commands), contextlib.redirect_stdout(io.StringIO()):
            lean.apply_user_defaults(state)
        self.assertTrue(commands.calls)
        self.assertEqual([call for call in commands.calls if call[1]], [])
        self.assertIn((("defaults", "delete", "com.apple.commerce", "AutoUpdate"), False), commands.calls)


class LocalCommandTests(unittest.TestCase):
    def test_run_captures_text_output_and_reports_missing_executables(self):
        result = lean.run(["sh", "-c", "printf out; printf err >&2; exit 3"], check=False)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (3, "out", "err"))
        missing = lean.run(["/nonexistent/f5-tool"], check=False)
        self.assertEqual((missing.returncode, missing.stdout), (127, ""))
        with self.assertRaises(subprocess.CalledProcessError):
            lean.run(["sh", "-c", "exit 4"])


class LeanJourneyTests(unittest.TestCase):
    """Drive `macos lean` through main() with every host command recorded."""

    SECTIONS = [
        ("User", "user", ["com.apple.user.target"]),
        ("System", "system", ["com.apple.system.target"]),
    ]
    PRESERVE = [("Preserved", [lean.PreserveCheck("com.apple.kept", "Kept", "system")])]

    def journey(self, argv, *, stop_error=None):
        commands = RecordingCommands({
            ("sw_vers", "-productVersion"): (0, "27.1\n", ""),
            ("sw_vers", "-buildVersion"): (0, "27A1\n", ""),
            ("networksetup", "-listallnetworkservices"): (0, "header\nWi-Fi\n", ""),
            ("defaults", "export", "NSGlobalDomain", "-"): (0, plistlib.dumps({}).decode(), ""),
        })
        workers = []

        class Worker:
            def __init__(self):
                self.events = []
                workers.append(self)

            def start(self):
                self.events.append("start")

            def stop(self):
                self.events.append("stop")
                if stop_error is not None:
                    raise stop_error

        output, errors = io.StringIO(), io.StringIO()
        labels = {"com.apple.user.target", "com.apple.system.target", "com.apple.kept"}
        with patch.object(lean, "run", commands), \
                patch.object(lean, "build_label_index", return_value=labels) as index, \
                patch.object(lean, "SudoWorker", Worker), \
                patch.object(lean, "DISABLE_SECTIONS", self.SECTIONS), \
                patch.object(lean, "PRESERVE_SECTIONS", self.PRESERVE), \
                patch.object(lean, "defaults_delete"), \
                contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            status = lean.main(argv)
        index.assert_called_once_with("27A1")
        return status, commands.calls, workers, output.getvalue(), errors.getvalue()

    def test_preview_modes_only_read_the_host(self):
        for argv, banner in ((["--audit"], "AUDIT (Golden Gate 27.1"),
                             (["--dry-run"], "DRY RUN (Golden Gate 27.1")):
            status, calls, workers, output, errors = self.journey(argv)
            self.assertEqual((status, errors), (0, ""), argv)
            self.assertEqual(workers, [], argv)
            self.assertEqual(set(calls), {
                (("sw_vers", "-productVersion"), False),
                (("sw_vers", "-buildVersion"), False),
                (("networksetup", "-listallnetworkservices"), False),
            }, argv)
            self.assertIn(banner, output.splitlines()[0], argv)

    def test_apply_routes_each_domain_and_exits_zero_when_verified(self):
        status, calls, workers, output, errors = self.journey([])
        self.assertEqual((status, errors), (0, ""))
        self.assertEqual([worker.events for worker in workers], [["start", "stop"]])
        uid = lean.os.getuid()
        for expected in (
            (("launchctl", "print-disabled", f"gui/{uid}"), False),
            (("launchctl", "print-disabled", "system"), True),
            (("launchctl", "disable", f"gui/{uid}/com.apple.user.target"), False),
            (("launchctl", "disable", "system/com.apple.system.target"), True),
            (("mdutil", "-a", "-i", "off"), True),
            (("tmutil", "disable"), True),
            (("networksetup", "-setv6off", "Wi-Fi"), True),
            (("launchctl", "enable", "system/com.apple.kept"), True),
        ):
            self.assertIn(expected, calls)
        self.assertIn("All preserved services verified OK.", output)
        self.assertTrue(output.startswith("macOS Lean — Golden Gate 27.1\n"))

    def test_revert_reenables_services_and_restores_indexing(self):
        status, calls, workers, output, errors = self.journey(["--revert"])
        self.assertEqual((status, errors), (0, ""))
        self.assertEqual([worker.events for worker in workers], [["start", "stop"]])
        uid = lean.os.getuid()
        for expected in (
            (("launchctl", "enable", f"gui/{uid}/com.apple.user.target"), False),
            (("launchctl", "enable", "system/com.apple.system.target"), True),
            (("mdutil", "-a", "-i", "on"), True),
            (("tmutil", "enable"), True),
        ):
            self.assertIn(expected, calls)
        self.assertNotIn((("launchctl", "enable", "system/com.apple.kept"), True), calls)
        self.assertIn("Re-enabled 2 service(s).", output)

    def test_a_sudo_worker_that_fails_to_stop_fails_the_run(self):
        status, _, _, _, errors = self.journey([], stop_error=OSError("sudo worker exited with status 1"))
        self.assertEqual(status, 1)
        self.assertIn("Error stopping sudo worker: sudo worker exited with status 1", errors)

    def test_host_errors_are_reported_with_status_one(self):
        with patch.object(lean, "apply_pmset", side_effect=OSError("pmset missing")):
            status, _, workers, output, errors = self.journey([])
        self.assertEqual(status, 1)
        self.assertEqual(errors, "Error: pmset missing\n")
        self.assertEqual([worker.events for worker in workers], [["start", "stop"]])
        self.assertNotIn("Reboot to finalize.", output)


if __name__ == "__main__":
    unittest.main()
