#!/usr/bin/env python3

import importlib.util
import importlib.machinery
import io
import plistlib
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch


loader = importlib.machinery.SourceFileLoader("macos_tool", str(Path(__file__).with_name("macos")))
spec = importlib.util.spec_from_loader(loader.name, loader)  # ty: ignore[invalid-argument-type] # typeshed LoaderProtocol still requires legacy load_module, which spec_from_loader never calls
assert spec is not None
macos = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(macos)


class PreferenceTests(unittest.TestCase):
    def test_lean_subcommand_forwards_arguments_and_status(self):
        with patch.object(macos.lean_command, "main", return_value=7) as lean_main:
            self.assertEqual(macos.main(["lean", "--audit"]), 7)
        lean_main.assert_called_once_with(["--audit"])

    def test_merge_preserves_unmanaged_values_at_each_dictionary_level(self):
        current = {"managed": {"enabled": False, "other": 4}, "unmanaged": "keep"}
        wanted = {"managed": {"enabled": True, "new": 5}}
        self.assertEqual(
            macos.merge_preferences(current, wanted),
            {"managed": {"enabled": True, "other": 4, "new": 5}, "unmanaged": "keep"},
        )

    def test_diff_tracks_add_remove_nested_and_plist_type_changes(self):
        before = {"nested": {"removed": 1, "kept": True}, "typed": True}
        after = {"nested": {"added": 2, "kept": True}, "typed": 1}
        self.assertEqual(
            macos.preference_differences(before, after),
            [("+", ("nested", "added")), ("-", ("nested", "removed")), ("~", ("typed",))],
        )

    def test_live_diff_ignores_unmanaged_nested_values(self):
        wanted = {"managed": {"enabled": True}}
        current = {"managed": {"enabled": True, "other": "keep"}, "extra": 2}
        self.assertEqual(macos.managed_differences(wanted, current), [])

    def test_promote_copies_only_selected_snapshot_keys_and_preserves_types(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            snapshot_path, manifest_path = root / "snapshot.plist", root / "manifest.plist"
            data = {
                "formatVersion": 1,
                "user": {"com.apple.dock": {"autohide": True, "count": 3}},
                "currentHost": {},
            }
            snapshot_path.write_bytes(plistlib.dumps(data))
            macos.promote(snapshot_path, manifest_path, ["com.apple.dock:autohide"])
            manifest = plistlib.loads(manifest_path.read_bytes())
            self.assertEqual(manifest["domains"], {"com.apple.dock": {"autohide": True}})
            self.assertEqual(manifest_path.stat().st_mode & 0o777, 0o644)

    def test_write_refuses_symlink_destination(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            target, link = root / "target.plist", root / "link.plist"
            target.write_bytes(b"original")
            link.symlink_to(target)
            with self.assertRaisesRegex(RuntimeError, "symlink"):
                macos.write_plist(link, {"value": True}, 0o600)
            self.assertEqual(target.read_bytes(), b"original")

    def test_apply_dry_run_does_not_import(self):
        with tempfile.TemporaryDirectory() as directory:
            manifest_path = Path(directory) / "manifest.plist"
            manifest_path.write_bytes(plistlib.dumps({
                "formatVersion": 1,
                "domains": {"com.apple.dock": {"autohide": True}},
            }))
            with patch.object(macos, "live_domains", return_value={"com.apple.dock"}), \
                    patch.object(macos, "export_domain", return_value={"autohide": False, "other": 1}), \
                    patch.object(macos, "defaults") as command, \
                    patch("sys.stdout", new_callable=io.StringIO) as output:
                macos.apply_manifest(manifest_path, True, None, [])
            command.assert_not_called()
            self.assertIn("would set user com.apple.dock/autohide", output.getvalue())

    def test_apply_merges_and_verifies_imported_domain(self):
        with tempfile.TemporaryDirectory() as directory:
            manifest_path = Path(directory) / "manifest.plist"
            manifest_path.write_bytes(plistlib.dumps({
                "formatVersion": 1,
                "domains": {"com.apple.dock": {"managed": {"enabled": True}}},
            }))
            actual = {"managed": {"enabled": False, "other": 1}, "unmanaged": 2}

            def run_defaults(scope, *arguments, input_data=None):
                nonlocal actual
                if arguments[:2] == ("import", "com.apple.dock"):
                    assert input_data is not None
                    actual = plistlib.loads(input_data)
                return b""

            with patch.object(macos, "live_domains", return_value={"com.apple.dock"}), \
                    patch.object(macos, "export_domain", side_effect=lambda *_: actual), \
                    patch.object(macos, "defaults", side_effect=run_defaults):
                macos.apply_manifest(manifest_path, False, None, [])
            self.assertEqual(actual, {
                "managed": {"enabled": True, "other": 1},
                "unmanaged": 2,
            })

    def test_apply_backup_selectively_restores_previous_keys(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest_path, backup_path = root / "manifest.plist", root / "rollback.plist"
            manifest_path.write_bytes(plistlib.dumps({
                "formatVersion": 1,
                "domains": {"com.apple.dock": {"added": True, "managed": 2}},
            }))
            actual = {"managed": 1, "unmanaged": 3}

            def run_defaults(scope, *arguments, input_data=None):
                nonlocal actual
                if arguments[:2] == ("import", "com.apple.dock"):
                    assert input_data is not None
                    actual = plistlib.loads(input_data)
                return b""

            with patch.object(macos, "live_domains", return_value={"com.apple.dock"}), \
                    patch.object(macos, "export_domain", side_effect=lambda *_: actual), \
                    patch.object(macos, "defaults", side_effect=run_defaults), \
                    patch("sys.stdout", new_callable=io.StringIO) as output:
                macos.apply_manifest(manifest_path, False, backup_path, [])
                self.assertTrue(actual["added"])
                macos.rollback(backup_path, False, [])
                macos.apply_manifest(manifest_path, False, None, [])
                macos.apply_manifest(manifest_path, False, None, [])
                macos.rollback(backup_path, False, [])
                macos.rollback(backup_path, False, [])
            self.assertEqual(output.getvalue().splitlines(), [
                "set user com.apple.dock/added", "set user com.apple.dock/managed",
                "removed user com.apple.dock/added", "restored user com.apple.dock/managed",
                "set user com.apple.dock/added", "set user com.apple.dock/managed",
                "Managed preferences already match.",
                "removed user com.apple.dock/added", "restored user com.apple.dock/managed",
                "Preferences already match the rollback.",
            ])

            self.assertEqual(actual, {"managed": 1, "unmanaged": 3})
            saved = plistlib.loads(backup_path.read_bytes())
            self.assertEqual(saved["domains"]["com.apple.dock"], {
                "added": {"present": False},
                "managed": {"present": True, "value": 1},
            })
            self.assertEqual(backup_path.stat().st_mode & 0o777, 0o600)

    def test_apply_restarts_only_named_running_apps_after_preferences_change(self):
        with tempfile.TemporaryDirectory() as directory:
            manifest_path = Path(directory) / "manifest.plist"
            manifest_path.write_bytes(plistlib.dumps({
                "formatVersion": 1,
                "domains": {"com.apple.dock": {"autohide": True}},
            }))
            actual = {"autohide": False}
            events = []

            def run_defaults(scope, *arguments, input_data=None):
                nonlocal actual
                if arguments[:2] == ("import", "com.apple.dock"):
                    events.append("apply")
                    assert input_data is not None
                    actual = plistlib.loads(input_data)
                return b""

            def quit_app(bundle_id):
                events.append(f"quit:{bundle_id}")
                return bundle_id == "running.app"

            with patch.object(macos, "live_domains", return_value={"com.apple.dock"}), \
                    patch.object(macos, "export_domain", side_effect=lambda *_: actual), \
                    patch.object(macos, "defaults", side_effect=run_defaults), \
                    patch.object(macos, "quit_app_if_running", side_effect=quit_app), \
                    patch.object(macos, "open_app", side_effect=lambda app: events.append(f"open:{app}")):
                macos.apply_manifest(manifest_path, False, None,
                                     ["running.app", "stopped.app"])

            self.assertEqual(events, [
                "quit:running.app", "quit:stopped.app", "apply", "open:running.app",
            ])

    def test_apply_reopens_apps_when_a_domain_write_fails(self):
        events = []
        changes = [("com.apple.dock", {"autohide": True}, [("~", ("autohide",))])]
        with patch.object(macos, "quit_app_if_running", return_value=True), \
                patch.object(macos, "defaults", side_effect=RuntimeError("write failed")), \
                patch.object(macos, "open_app", side_effect=lambda app: events.append(app)):
            with self.assertRaisesRegex(RuntimeError, "write failed"):
                macos.update_domains(changes, ["running.app"], "set")
        self.assertEqual(events, ["running.app"])


    def test_scrub_snapshot_drops_sensitive_domains_and_keys(self):
        snapshot = {
            "formatVersion": 1,
            "capturedAt": "t",
            "macOSVersion": "27.0.1",
            "macOSBuild": "26A434",
            "user": {
                "com.apple.dock": {"autohide": True, "persistent-apps": []},
                "ai.perplexity.macv3": {"token": "secret", "KeyboardShortcuts_toggleVisor": "x"},
                "com.apple.suggestions": {"UserAccountsPersistedState": ["x", "person@example.com"]},
                "com.apple.cmfsyncagent": {"mail": "a@b.example"},
                "TokenBucketRateLimiter": {"SKDUserDefaultsRoot": {}},
                "io.tailscale.ipn.macsys": {"com.tailscale.cached.profiles": b"data"},
            },
            "currentHost": {
                "-g": {"com.apple.trackpad.scaling": 1.5},
                "com.apple.imservice.SMS": {"Accounts": {"A": {"DisplayName": "+15555550100"}}},
                "com.apple.sharingd": {"StreamID": "abc", "ok": 1},
                "com.apple.AOSKit.RegInfo": {"lastComputerName": "SERIAL"},
                "com.apple.controlcenter": {"Bluetooth": 2, "LastSelectedDisplayUUID": "u", "IRServiceToken": b"t"},
            },
        }
        cleaned = macos.scrub_snapshot(snapshot)
        self.assertEqual(cleaned["user"], {"com.apple.dock": {"autohide": True, "persistent-apps": []}})
        self.assertEqual(
            cleaned["currentHost"],
            {"-g": {"com.apple.trackpad.scaling": 1.5}, "com.apple.controlcenter": {"Bluetooth": 2}},
        )

    def test_scrub_snapshot_redacts_tokens_emails_and_phone_values(self):
        snapshot = {
            "formatVersion": 1, "user": {
                "com.example.app": {
                    "access_token": "eyJaaa.bbb.ccc",
                    "apiKey": "secret",
                    "contact": "person@example.com",
                    "smsLogin": "P:+15555550100",
                    "name": "ok",
                    "count": 3,
                },
            }, "currentHost": {},
        }
        cleaned = macos.scrub_snapshot(snapshot)
        # Credential-named keys are dropped with their values, not kept as placeholders.
        self.assertEqual(cleaned["user"]["com.example.app"], {
            "contact": macos.REDACTED,
            "smsLogin": "P:" + macos.REDACTED,
            "name": "ok",
            "count": 3,
        })

    def test_scrub_snapshot_redacts_jwt_in_utf8_blob(self):
        jwt = b'{"token":"eyJ' + b'a' * 20 + b'.' + b'b' * 20 + b'.' + b'c' * 20 + b'"}'
        snapshot = {"formatVersion": 1, "user": {"com.example.app": {"payload": jwt}}, "currentHost": {}}
        cleaned = macos.scrub_snapshot(snapshot)
        self.assertNotIn(b"eyJ", cleaned["user"]["com.example.app"]["payload"])
        self.assertIn(macos.REDACTED.encode(), cleaned["user"]["com.example.app"]["payload"])

    def test_snapshot_command_writes_scrubbed_output(self):
        class Result:
            def __init__(self, text):
                self.stdout = text.encode()
                self.returncode = 0

        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "snap.plist"
            with patch.object(macos.subprocess, "run", side_effect=[Result("27.0.1\n"), Result("26A434\n")]) as run, \
                    patch.object(macos, "capture_scope", side_effect=[
                        {"ai.perplexity.macv3": {"token": "x"}, "com.apple.dock": {"autohide": True}},
                        {"com.apple.imservice.SMS": {"Accounts": {"A": {"DisplayName": "+15555550100"}}}},
                    ]) as capture, patch.object(macos.sys, "platform", "darwin"), \
                    patch("sys.stdout", new_callable=io.StringIO):
                self.assertEqual(macos.main(["snapshot", str(out)]), 0)
            self.assertEqual(out.stat().st_mode & 0o777, 0o600)
            self.assertEqual([call.args[0] for call in run.call_args_list],
                             [["sw_vers", "-productVersion"], ["sw_vers", "-buildVersion"]])
            self.assertEqual([call.kwargs for call in run.call_args_list],
                             [{"capture_output": True, "check": True}] * 2)
            self.assertEqual([call.args for call in capture.call_args_list], [("user",), ("currentHost",)])
            saved = macos.validate_snapshot(macos.load_plist(out, "snapshot"))
            self.assertEqual((saved["formatVersion"], saved["macOSVersion"], saved["macOSBuild"]),
                             (1, "27.0.1", "26A434"))
            self.assertIsInstance(saved["capturedAt"], macos.dt.datetime)
            self.assertEqual(saved["user"], {"com.apple.dock": {"autohide": True}})
            self.assertEqual(saved["currentHost"], {})

    def test_rollback_dry_run_lists_restores_and_removals_without_writing(self):
        with tempfile.TemporaryDirectory() as directory:
            backup_path = Path(directory) / "rollback.plist"
            backup_path.write_bytes(plistlib.dumps({
                "formatVersion": 1,
                "kind": "rollback",
                "domains": {"com.apple.dock": {
                    "added": {"present": False},
                    "managed": {"present": True, "value": 1},
                }},
            }))
            with patch.object(macos, "live_domains", return_value={"com.apple.dock"}), \
                    patch.object(macos, "export_domain", return_value={"added": True, "managed": 2}), \
                    patch.object(macos, "defaults") as command, \
                    patch.object(macos, "quit_app_if_running") as quit_app, \
                    patch("sys.stdout", new_callable=io.StringIO) as output:
                macos.rollback(backup_path, True, ["com.apple.dock"])
            command.assert_not_called()
            quit_app.assert_not_called()
            self.assertEqual(output.getvalue().splitlines(), [
                "would remove user com.apple.dock/added",
                "would restore user com.apple.dock/managed",
                "would restart com.apple.dock if running",
            ])

    def test_malformed_rollback_files_are_refused_before_any_write(self):
        cases = {
            "not a rollback": {"formatVersion": 1, "kind": "manifest", "domains": {}},
            "existed": {"formatVersion": 1, "kind": "rollback",
                        "domains": {"d": {"k": {"present": 1}}}},
            "saved value": {"formatVersion": 1, "kind": "rollback",
                            "domains": {"d": {"k": {"present": True}}}},
            "unsupported rollback format": {"formatVersion": 2, "kind": "rollback", "domains": {}},
            "must be a dictionary": {"formatVersion": 1, "kind": "rollback", "domains": []},
        }
        with tempfile.TemporaryDirectory() as directory:
            for message, content in cases.items():
                backup_path = Path(directory) / "rollback.plist"
                backup_path.write_bytes(plistlib.dumps(content))
                errors = io.StringIO()
                with patch.object(macos, "defaults") as command, \
                        patch.object(macos.sys, "platform", "darwin"), \
                        patch("sys.stderr", errors):
                    self.assertEqual(macos.main(["rollback", str(backup_path)]), 1, message)
                command.assert_not_called()
                self.assertIn(message, errors.getvalue())
                self.assertTrue(errors.getvalue().startswith("macos: "), message)

    def test_malformed_manifests_are_refused(self):
        cases = {
            "at least one preference domain": {"formatVersion": 1, "domains": {}},
            "unsupported manifest format": {"formatVersion": True, "domains": {"d": {}}},
            "map names to preference dictionaries": {"formatVersion": 1, "domains": {"d": [1]}},
        }
        with tempfile.TemporaryDirectory() as directory:
            for message, content in cases.items():
                manifest_path = Path(directory) / "manifest.plist"
                manifest_path.write_bytes(plistlib.dumps(content))
                with patch.object(macos, "defaults") as command:
                    with self.assertRaisesRegex(RuntimeError, message):
                        macos.apply_manifest(manifest_path, False, None, [])
                command.assert_not_called()

    def test_defaults_runs_in_the_requested_scope_and_raises_on_failure(self):
        calls = []

        def run(argv, **kwargs):
            calls.append(argv)
            self.assertEqual(kwargs, {"input": None, "capture_output": True, "check": False})
            code = 0 if argv[-1] == "domains" else 1
            return SimpleNamespace(returncode=code, stdout=b"com.b, NSGlobalDomain, com.a\n",
                                   stderr=b"Domain missing does not exist\n")

        with patch.object(macos.subprocess, "run", side_effect=run):
            self.assertEqual(macos.domains("currentHost"), ["-g", "com.a", "com.b"])
            with self.assertRaisesRegex(RuntimeError, "defaults export missing - failed: Domain missing does not exist"):
                macos.export_domain("user", "missing")
        self.assertEqual(calls, [
            ["defaults", "-currentHost", "domains"],
            ["defaults", "export", "missing", "-"],
        ])
        with patch.object(macos, "defaults", return_value=plistlib.dumps(["not", "a", "domain"])):
            with self.assertRaisesRegex(RuntimeError, "non-dictionary domain: odd"):
                macos.export_domain("user", "odd")

    def test_live_diff_reports_missing_and_changed_managed_values(self):
        with tempfile.TemporaryDirectory() as directory:
            manifest_path = Path(directory) / "manifest.plist"
            manifest_path.write_bytes(plistlib.dumps({
                "formatVersion": 1,
                "domains": {
                    "-g": {"AppleInterfaceStyle": "Dark"},
                    "com.apple.dock": {"autohide": True, "tile/size~px": 48},
                    "com.example.absent": {"enabled": True},
                },
            }))
            exported = {"-g": {"AppleInterfaceStyle": "Dark"}, "com.apple.dock": {"autohide": 1}}
            with patch.object(macos, "live_domains", return_value={"com.apple.dock"}), \
                    patch.object(macos, "export_domain", side_effect=lambda scope, domain: exported[domain]) as export, \
                    patch("sys.stdout", new_callable=io.StringIO) as output:
                macos.compare_live(manifest_path)
            self.assertEqual(output.getvalue().splitlines(), [
                "~ user com.apple.dock/autohide",
                "! user com.apple.dock/tile~1size~0px",
                "! user com.example.absent/enabled",
            ])
            self.assertEqual([call.args for call in export.call_args_list],
                             [("user", "-g"), ("user", "com.apple.dock")])
            exported["com.apple.dock"] = {"autohide": True, "tile/size~px": 48}
            manifest_path.write_bytes(plistlib.dumps({"formatVersion": 1, "domains": {
                "-g": {"AppleInterfaceStyle": "Dark"},
                "com.apple.dock": {"autohide": True, "tile/size~px": 48},
            }}))
            with patch.object(macos, "live_domains", return_value={"com.apple.dock"}), \
                    patch.object(macos, "export_domain", side_effect=lambda scope, domain: exported[domain]), \
                    patch("sys.stdout", new_callable=io.StringIO) as output:
                macos.compare_live(manifest_path)
            self.assertEqual(output.getvalue(), "Managed preferences match.\n")

    def test_snapshot_diff_reports_each_scope_and_says_when_nothing_changed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            before, after = root / "before.plist", root / "after.plist"
            before.write_bytes(plistlib.dumps({"formatVersion": 1, "user": {"d": {"a": 1}},
                                               "currentHost": {"h": {"b": 1}}}))
            after.write_bytes(plistlib.dumps({"formatVersion": 1, "user": {"d": {"a": 2}},
                                              "currentHost": {}}))
            with patch("sys.stdout", new_callable=io.StringIO) as output:
                macos.compare_snapshots(before, after)
            self.assertEqual(output.getvalue().splitlines(), ["~ user d/a", "- currentHost h/b"])
            with patch("sys.stdout", new_callable=io.StringIO) as output:
                macos.compare_snapshots(before, before)
            self.assertEqual(output.getvalue().splitlines(), ["No preference changes."])
            with patch.object(macos.sys, "platform", "darwin"), \
                    patch("sys.stdout", new_callable=io.StringIO) as output:
                self.assertEqual(macos.main(["diff", "--snapshots", str(before), str(after)]), 0)
            self.assertEqual(output.getvalue().splitlines(), ["~ user d/a", "- currentHost h/b"])
            manifest = root / "manifest.plist"
            manifest.write_bytes(plistlib.dumps({"formatVersion": 1, "domains": {"d": {"a": 2}}}))
            with patch.object(macos, "live_domains", return_value={"d"}), \
                    patch.object(macos, "export_domain", return_value={"a": 2}), \
                    patch.object(macos.sys, "platform", "darwin"), \
                    patch("sys.stdout", new_callable=io.StringIO) as output:
                self.assertEqual(macos.main(["diff", "--live", str(manifest)]), 0)
            self.assertEqual(output.getvalue(), "Managed preferences match.\n")

    def test_sensitive_key_names_are_recognised_by_shape(self):
        dropped = ("refreshToken", "client_secret", "Password", "api-key", "Access.Token",
                   "primaryEmailAddress", "SerialNumber", "iCloudMigration_1234567890",
                   "AccountDSID", "DSID", "x_icloud_1234567890", "x_account_1234567890",
                   "x_aoskit_1234567890", "x_migration_1234567890")
        kept = ("Tokens", "tokenizer", "PasswordHint", "WindowCount", "build_1234567890")
        for key in dropped:
            self.assertTrue(macos._sensitive_key_name(key), key)
        for key in kept:
            self.assertFalse(macos._sensitive_key_name(key), key)

    def test_non_macos_hosts_are_refused(self):
        with patch.object(macos.sys, "platform", "linux"), \
                patch("sys.stderr", new_callable=io.StringIO) as errors:
            self.assertEqual(macos.main(["diff", "--snapshots", "a", "b"]), 2)
        self.assertEqual(errors.getvalue(), "macos requires macOS\n")

    def test_scrub_cleans_every_scope_even_when_one_is_missing(self):
        cleaned = macos.scrub_snapshot({"formatVersion": 1, "user": None, "currentHost": {
            "com.apple.sharingd": {"ok": 1},
            "com.example.app": {"contact": "person@example.com", "DSID": "1"},
        }})
        self.assertIsNone(cleaned["user"])
        self.assertEqual(cleaned["currentHost"], {"com.example.app": {"contact": macos.REDACTED}})

    def test_phone_numbers_are_redacted_only_when_written_like_phone_numbers(self):
        cases = {
            "call (555) 555-0100": "call " + macos.REDACTED,
            "555 555-0100": macos.REDACTED,
            "+1 555 555 0100": macos.REDACTED,
            "5555550100": "5555550100",
            "id 5555550100": "id 5555550100",
        }
        for text, expected in cases.items():
            self.assertEqual(macos._redact_text(text), expected, text)

    def test_structural_comparisons_distinguish_shape_changes(self):
        self.assertFalse(macos.values_equal([1], [1, 2]))
        self.assertFalse(macos.values_equal({"a": 1}, {"a": 1, "b": 2}))
        self.assertTrue(macos.values_equal({"a": [1, {"b": True}]}, {"a": [1, {"b": True}]}))
        self.assertEqual(macos.preference_differences({"a": 1}, "x"), [("~", ())])
        self.assertEqual(macos.managed_differences({"a": {"b": 1}}, {"a": 2}), [("~", ("a",))])
        self.assertEqual(macos.merge_preferences({"a": 1}, {"a": {"b": 1}}), {"a": {"b": 1}})

    def test_snapshot_and_rollback_shapes_are_checked_field_by_field(self):
        for value in ({"formatVersion": 2, "user": {}, "currentHost": {}},
                      {"formatVersion": 1, "user": {"d": []}, "currentHost": {}},
                      {"formatVersion": 1, "user": {}}):
            with self.assertRaises(RuntimeError, msg=value):
                macos.validate_snapshot(value)
        for domains in ({"d": []}, {"d": {"k": []}}):
            with self.assertRaisesRegex(RuntimeError, "rollback", msg=domains):
                macos.validate_rollback({"formatVersion": 1, "kind": "rollback", "domains": domains})
        for selection in ("dock", ":key", "dock:"):
            with self.assertRaisesRegex(RuntimeError, "DOMAIN:KEY", msg=selection):
                macos.parse_selection(selection)

    def test_promote_adds_to_an_existing_manifest(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            snapshot_path, manifest_path = root / "snapshot.plist", root / "manifest.plist"
            snapshot_path.write_bytes(plistlib.dumps({
                "formatVersion": 1,
                "user": {"com.apple.dock": {"autohide": True, "tilesize": 48}},
                "currentHost": {},
            }))
            with patch.object(macos.sys, "platform", "darwin"), \
                    patch("sys.stdout", new_callable=io.StringIO) as output:
                for key in ("autohide", "tilesize"):
                    self.assertEqual(macos.main(["promote", str(snapshot_path), str(manifest_path),
                                                 "--select", f"com.apple.dock:{key}"]), 0)
            self.assertEqual(output.getvalue().count(f"Updated manifest {manifest_path}"), 2)
            manifest = plistlib.loads(manifest_path.read_bytes())
            self.assertEqual(manifest["domains"], {"com.apple.dock": {"autohide": True, "tilesize": 48}})
            with self.assertRaisesRegex(RuntimeError, "no user preference com.apple.dock:missing"):
                macos.promote(snapshot_path, manifest_path, ["com.apple.dock:missing"])

    def test_apply_never_overwrites_an_existing_rollback_file(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest_path, backup_path = root / "manifest.plist", root / "rollback.plist"
            manifest_path.write_bytes(plistlib.dumps({
                "formatVersion": 1, "domains": {"com.apple.dock": {"autohide": True}},
            }))
            backup_path.write_bytes(b"earlier rollback")
            with patch.object(macos, "live_domains", return_value={"com.apple.dock"}), \
                    patch.object(macos, "export_domain", return_value={"autohide": False}), \
                    patch.object(macos, "defaults") as command:
                with self.assertRaises(FileExistsError):
                    macos.apply_manifest(manifest_path, False, backup_path, [])
            command.assert_not_called()
            self.assertEqual(backup_path.read_bytes(), b"earlier rollback")
            self.assertEqual(sorted(path.name for path in root.iterdir()),
                             ["manifest.plist", "rollback.plist"])

    def test_apply_dry_run_names_the_backup_and_reports_a_match(self):
        with tempfile.TemporaryDirectory() as directory:
            manifest_path = Path(directory) / "manifest.plist"
            manifest_path.write_bytes(plistlib.dumps({
                "formatVersion": 1, "domains": {"com.apple.dock": {"autohide": True}},
            }))
            for current, expected in (
                ({"autohide": False}, ["would set user com.apple.dock/autohide",
                                       "would save rollback to backup.plist",
                                       "would restart com.apple.dock if running"]),
                ({"autohide": True}, ["would save rollback to backup.plist",
                                      "Managed preferences already match."]),
            ):
                with patch.object(macos, "live_domains", return_value={"com.apple.dock"}), \
                        patch.object(macos, "export_domain", return_value=current), \
                        patch.object(macos.sys, "platform", "darwin"), \
                        patch("sys.stdout", new_callable=io.StringIO) as output:
                    self.assertEqual(macos.main(["apply", str(manifest_path), "--dry-run",
                                                 "--backup", "backup.plist",
                                                 "--restart", "com.apple.dock"]), 0)
                self.assertEqual(output.getvalue().splitlines(), expected, current)

    def test_a_domain_that_does_not_verify_fails_and_reopens_apps(self):
        events = []
        changes = [("com.apple.dock", {"autohide": True}, [("-", ("old",)), ("~", ("autohide",))])]
        with patch.object(macos, "quit_app_if_running", return_value=True), \
                patch.object(macos, "defaults", side_effect=lambda *a, **k: events.append(a[:3]) or b""), \
                patch.object(macos, "export_domain", return_value={"autohide": False}), \
                patch.object(macos, "open_app", side_effect=lambda app: events.append(app)), \
                patch("sys.stdout", new_callable=io.StringIO) as output:
            with self.assertRaisesRegex(RuntimeError, "verification failed after set com.apple.dock"):
                macos.update_domains(changes, ["running.app"], "set")
        self.assertEqual(events, [("user", "import", "com.apple.dock"), "running.app"])
        self.assertEqual(output.getvalue(), "")
        with patch.object(macos, "quit_app_if_running", return_value=True), \
                patch.object(macos, "defaults", return_value=b""), \
                patch.object(macos, "export_domain", return_value={"autohide": True}), \
                patch.object(macos, "open_app", side_effect=RuntimeError("could not reopen a")), \
                patch("sys.stdout", new_callable=io.StringIO) as output:
            with self.assertRaisesRegex(RuntimeError, "^app restart failed: a.app: could not reopen a; b.app: could not reopen a$"):
                macos.update_domains(changes, ["b.app", "a.app"], "restored")
        self.assertEqual(output.getvalue().splitlines(), [
            "removed user com.apple.dock/old", "restored user com.apple.dock/autohide",
        ])

    def test_app_restart_reads_the_applescript_answer(self):
        def answer(stdout, returncode=0):
            return SimpleNamespace(returncode=returncode, stdout=stdout, stderr="not allowed\n")

        for response, expected in ((answer("running\n"), True), (answer("stopped\n"), False)):
            with patch.object(macos.subprocess, "run", return_value=response) as run:
                self.assertIs(macos.quit_app_if_running("com.apple.dock"), expected)
            argv = run.call_args.args[0]
            self.assertEqual((argv[0], argv[1], argv[3]), ("osascript", "-e", "com.apple.dock"))
            self.assertEqual(run.call_args.kwargs, {"capture_output": True, "text": True, "check": False})
        for response, message in ((answer("", 1), "could not quit com.apple.dock: not allowed"),
                                  (answer("maybe\n"), "unexpected response while checking com.apple.dock: maybe")):
            with patch.object(macos.subprocess, "run", return_value=response):
                with self.assertRaisesRegex(RuntimeError, message):
                    macos.quit_app_if_running("com.apple.dock")
        with patch.object(macos.subprocess, "run", return_value=answer("", 1)) as run:
            with self.assertRaisesRegex(RuntimeError, "could not reopen com.apple.dock: not allowed"):
                macos.open_app("com.apple.dock")
        self.assertEqual(run.call_args.args[0], ["open", "-b", "com.apple.dock"])
        self.assertEqual(run.call_args.kwargs, {"capture_output": True, "text": True, "check": False})


if __name__ == "__main__":
    unittest.main()
