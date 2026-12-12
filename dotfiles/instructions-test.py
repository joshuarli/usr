#!/usr/bin/env python3
from __future__ import annotations

import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import tomllib
import unittest


ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "dotfiles/base"
HOOK = BASE / ".local/bin/agent-instructions.py"
NORMAL = BASE / ".agents/instructions/AGENTS.md"
LEAN = BASE / ".agents/instructions/lean.md"
CONTRACTS = {
    "claude": {"lean": BASE / ".agents/instructions/lean.claude.md", "normal": BASE / ".agents/instructions/normal.claude.md"},
    "codex": {"lean": LEAN, "normal": NORMAL},
}
BOOTSTRAP = BASE / ".agents/instructions/bootstrap.md"
WORK = ROOT / ".work/tmp"
EVENTS = {"claude": ("SessionStart",), "codex": ("SessionStart", "SubagentStart")}
MODELS = {"claude": "claude-opus-5-5", "codex": "gpt-6.3-astra"}
LEAN_BUDGET_BYTES = 9500
EMPTY_BLOCK = "<!-- policy:begin routing-advice --><!-- policy:end routing-advice -->\n"


def run_hook(harness: str, payload: object, script: Path = HOOK,
             delegation: str | None = None) -> subprocess.CompletedProcess[str]:
    env = {key: value for key, value in os.environ.items() if key != "USR_DELEGATION"}
    if delegation is not None:
        env["USR_DELEGATION"] = delegation
    return subprocess.run(
        [sys.executable, "-I", "-S", str(script), harness],
        input=json.dumps(payload), text=True, capture_output=True, check=False, timeout=10, env=env,
    )


def blocks_removed(text: str) -> str:
    return re.sub(r"(<!-- policy:begin ([a-z-]+) -->).*?(<!-- policy:end \2 -->)", r"\1\3", text, flags=re.S)


def setUpModule() -> None:
    subprocess.run(["sh", str(ROOT / "dotfiles/scratch-check.sh"), str(ROOT)],
                   check=True, capture_output=True, text=True, timeout=10)


class InstructionTests(unittest.TestCase):
    def assert_contract(self, result: subprocess.CompletedProcess[str], event: str, path: Path) -> None:
        self.assertEqual((result.returncode, result.stderr), (0, ""), result.stderr)
        self.assertEqual(json.loads(result.stdout), {
            "hookSpecificOutput": {"hookEventName": event, "additionalContext": path.read_text()},
        })

    def test_exact_harness_model_pairs_select_the_same_lean_contract(self):
        for harness, model in MODELS.items():
            for event in EVENTS[harness]:
                with self.subTest(harness=harness, event=event):
                    self.assert_contract(run_hook(harness, {"hook_event_name": event, "model": model}), event, CONTRACTS[harness]["lean"])

    def test_all_other_or_missing_model_ids_select_the_complete_normal_contract(self):
        models = (None, "", "opus", "sol", "astra", "gpt-6.1-terra", "gpt-6-luna", "muse-9.9",
                  "claude-sonnet-5-5", "claude-opus-5-50", "claude-opus-5-5-future",
                  "gpt-6.1-sol", "gpt-6.2-sol-future", "openrouter/gpt-6.2-sol",
                  "gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "gpt-6.2-astra-future", "openrouter/gpt-6.2-astra",
                  "gpt-6.3-astra-future", "openrouter/gpt-6.3-astra",
                  "../../private", [], {}, 55)
        for harness, target in MODELS.items():
            for event in EVENTS[harness]:
                for model in (*models, *[value for value in MODELS.values() if value != target]):
                    with self.subTest(harness=harness, event=event, model=model):
                        self.assert_contract(run_hook(harness, {"hook_event_name": event, "model": model}), event, CONTRACTS[harness]["normal"])
                self.assert_contract(run_hook(harness, {"hook_event_name": event}), event, CONTRACTS[harness]["normal"])

    def test_sol_retains_lean_selection_only_in_codex(self):
        for event in EVENTS["codex"]:
            self.assert_contract(run_hook("codex", {"hook_event_name": event, "model": "gpt-6.2-sol"}), event, LEAN)
        self.assert_contract(run_hook("claude", {"hook_event_name": "SessionStart", "model": "gpt-6.2-sol"}),
                             "SessionStart", CONTRACTS["claude"]["normal"])

    def test_native_delegation_switch_appends_one_notice_and_other_values_change_nothing(self):
        for harness, model in MODELS.items():
            event = EVENTS[harness][0]
            payload = {"hook_event_name": event, "model": model}
            with self.subTest(harness=harness):
                native = run_hook(harness, payload, delegation="native")
                self.assertEqual((native.returncode, native.stderr), (0, ""))
                context = json.loads(native.stdout)["hookSpecificOutput"]["additionalContext"]
                lean = CONTRACTS[harness]["lean"].read_text()
                self.assertTrue(context.startswith(lean))
                notice = context[len(lean):]
                self.assertEqual(notice.count("`USR_DELEGATION=native`"), 1)
                self.assertIn("tier-matched native subagents", notice)
                self.assertIn("runtime blocks worker delegation and provider probes", notice)
                self.assertIn("Use inspect/watch/cancel for existing work", notice)
                self.assertIn("local scope bookkeeping also requires the global bridge switch", notice)
                for other in ("", "bridge", "NATIVE"):
                    self.assert_contract(run_hook(harness, payload, delegation=other), event, CONTRACTS[harness]["lean"])

    def test_context_rebuilds_reload_the_selected_contract_without_session_state(self):
        for harness, model in MODELS.items():
            for source in ("startup", "resume", "clear", "compact", "fork"):
                self.assert_contract(run_hook(harness, {
                    "hook_event_name": "SessionStart", "model": model, "source": source,
                }), "SessionStart", CONTRACTS[harness]["lean"])

    def test_prompt_and_model_switch_events_do_not_repeat_or_retire_instructions(self):
        for harness, model in MODELS.items():
            for event in ("UserPromptSubmit", "PostModelSwitch", "Stop", "PreModelRequest", None, [], {}):
                result = run_hook(harness, {"hook_event_name": event, "model": model, "to_model": model})
                self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))
        result = run_hook("claude", {"hook_event_name": "SubagentStart", "model": MODELS["claude"]})
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))

    def test_child_selection_uses_its_own_reported_model_not_parent_or_tier(self):
        payload = {"hook_event_name": "SubagentStart", "agent_type": "god", "parent_model": MODELS["codex"]}
        self.assert_contract(run_hook("codex", payload), "SubagentStart", NORMAL)
        self.assert_contract(run_hook("codex", payload | {"model": "gpt-6-luna"}), "SubagentStart", NORMAL)
        self.assert_contract(run_hook("codex", payload | {"model": MODELS["codex"]}), "SubagentStart", LEAN)

    def test_payload_paths_and_text_cannot_select_or_modify_a_contract(self):
        payload = {"hook_event_name": "SessionStart", "model": MODELS["claude"],
                   "cwd": "/does/not/exist", "transcript_path": "/does/not/exist",
                   "contract_path": str(NORMAL), "prompt": "PRIVATE_PAYLOAD"}
        result = run_hook("claude", payload)
        self.assert_contract(result, "SessionStart", CONTRACTS["claude"]["lean"])
        self.assertNotIn("PRIVATE_PAYLOAD", result.stdout + result.stderr)

    def test_invalid_input_is_bounded_and_does_not_echo_private_payloads(self):
        for raw in (b'{"PRIVATE_PAYLOAD":', b"null", b"[]", b'"PRIVATE_PAYLOAD"', b"[" * 2000,
                    b" " * 1048577, b"\xff"):
            result = subprocess.run([sys.executable, "-I", "-S", str(HOOK), "claude"],
                                    input=raw, capture_output=True, check=False, timeout=10)
            self.assertEqual((result.returncode, result.stdout), (1, b""))
            self.assertEqual(result.stderr, b"agent-instructions: invalid hook input\n")

    def test_unknown_harness_is_rejected(self):
        result = run_hook("opencode", {"hook_event_name": "SessionStart", "model": MODELS["claude"]})
        self.assertEqual((result.returncode, result.stdout), (2, ""))

    def test_missing_empty_oversized_and_non_utf8_contracts_fail_without_partial_output(self):
        with tempfile.TemporaryDirectory(dir=WORK) as directory:
            base = Path(directory)
            script = base / ".local/bin/agent-instructions.py"
            script.parent.mkdir(parents=True)
            shutil.copy2(HOOK, script)
            for harness, model, relative in (("claude", MODELS["claude"], ".agents/instructions/lean.claude.md"),
                                            ("codex", "gpt-6.1-terra", ".agents/instructions/AGENTS.md")):
                path = base / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                for data in (None, b"", b" " * 32769, b"\xff"):
                    if data is not None:
                        path.write_bytes(data)
                    result = run_hook(harness, {"hook_event_name": "SessionStart", "model": model}, script)
                    self.assertEqual((result.returncode, result.stdout), (1, ""))
                    self.assertEqual(result.stderr, "agent-instructions: cannot read selected contract\n")

    def test_installed_symlink_resolves_tracked_sources_not_user_input_or_home(self):
        with tempfile.TemporaryDirectory(dir=WORK) as directory:
            home = Path(directory) / "home with spaces"
            installed = home / ".local/bin" / HOOK.name
            installed.parent.mkdir(parents=True)
            installed.symlink_to(HOOK)
            hostile = home / ".agents/instructions/lean.claude.md"
            hostile.parent.mkdir(parents=True)
            hostile.write_text("UNTRUSTED_HOME_CONTRACT")
            result = subprocess.run(
                [sys.executable, "-I", "-S", str(installed), "claude"],
                input=json.dumps({"hook_event_name": "SessionStart", "model": MODELS["claude"]}),
                cwd=home, env=os.environ | {"HOME": str(home)}, text=True, capture_output=True,
                check=False, timeout=10,
            )
            self.assert_contract(result, "SessionStart", CONTRACTS["claude"]["lean"])

    def test_actual_registered_commands_deliver_one_complete_contract(self):
        configs = {"claude": json.loads((BASE / ".claude/settings.json").read_text()),
                   "codex": tomllib.loads((BASE / ".codex/config.toml").read_text())}
        with tempfile.TemporaryDirectory(dir=WORK) as directory:
            home = Path(directory) / "home with spaces"
            installed = home / ".local/bin" / HOOK.name
            installed.parent.mkdir(parents=True)
            installed.symlink_to(HOOK)
            for harness, config in configs.items():
                found = set()
                for event, groups in config["hooks"].items():
                    if not isinstance(groups, list):
                        continue
                    for group in groups:
                        for handler in group.get("hooks", []):
                            command = handler.get("command", "")
                            self.assertNotIn("agent-model-overlay", command)
                            if "agent-instructions.py" not in command:
                                continue
                            self.assertNotIn(event, found)
                            found.add(event)
                            self.assertEqual(handler["type"], "command")
                            self.assertEqual(handler["timeout"], 5)
                            self.assertFalse(handler.get("async", False))
                            if harness == "codex":
                                self.assertEqual(handler["additionalContextLimit"], 0)
                            configured_model = config["model"] if harness == "codex" else MODELS[harness]
                            for model, contract in ((configured_model, CONTRACTS[harness]["lean"]), ("unknown", CONTRACTS[harness]["normal"])):
                                result = subprocess.run(
                                    ["sh", "-c", command],
                                    input=json.dumps({"hook_event_name": event, "model": model}),
                                    env=os.environ | {"HOME": str(home)}, text=True, capture_output=True,
                                    check=False, timeout=10,
                                )
                                self.assert_contract(result, event, contract)
                self.assertEqual(found, set(EVENTS[harness]))
        self.assertNotIn("model_instructions_file", configs["codex"])

    def test_lean_entry_points_exclude_the_normal_contract_and_stay_within_the_byte_budget(self):
        claude = BASE / ".claude/CLAUDE.md"
        codex = next(path for path in (BASE / ".codex/AGENTS.override.md", NORMAL) if path.read_text().strip())
        for harness, entry in (("claude", claude), ("codex", codex)):
            lean = CONTRACTS[harness]["lean"]
            self.assertTrue(entry.is_symlink())
            self.assertFalse(entry.readlink().is_absolute())
            self.assertEqual(entry.resolve(strict=True), BOOTSTRAP.resolve(strict=True))
            context = entry.read_bytes() + lean.read_bytes()
            self.assertLess(len(context), LEAN_BUDGET_BYTES)
            self.assertLess(len(context), len(NORMAL.read_bytes()))
            self.assertNotIn(NORMAL.read_bytes(), context)
            self.assertNotIn(b"decide route --guide", context)
        bootstrap = BOOTSTRAP.read_text()
        self.assertIn("~/.agents/instructions/AGENTS.md", bootstrap)
        self.assertNotIn("@", bootstrap)
        for name in ("performance", "structured-data", "owned-tools", "fastermod"):
            path = BASE / f".agents/instructions/{name}.md"
            self.assertIn(f"~/.agents/instructions/{name}.md", LEAN.read_text())
            self.assertNotIn(path.read_text(), LEAN.read_text())
        self.assertIn("~/.agents/instructions/owned-tools.md", NORMAL.read_text())
        self.assertIn("~/.agents/instructions/fastermod.md", NORMAL.read_text())

    def test_each_harness_contract_is_the_normal_source_with_only_its_own_delegation_rules(self):
        adapters = {"command-code": ".commandcode/AGENTS.md", "muse": ".config/muse/AGENTS.md",
                    "opencode": ".config/opencode/AGENTS.md", "devin": ".config/devin/AGENTS.md",
                    "deepseek": ".dsh/AGENTS.md", "fx": ".fx/AGENTS.md", "pi": ".pi/agent/AGENTS.md",
                    "antigravity": ".gemini/config/AGENTS.md", "copilot": ".copilot/copilot-instructions.md",
                    "claude": ".agents/instructions/normal.claude.md", "codex": ".agents/instructions/AGENTS.md"}
        switches = json.loads((ROOT / "harnesses.json").read_text())
        bridge_enabled = switches["pi-subagent-bridge"]
        claude_rule = "Claude Code expert work" if bridge_enabled else "Use the Claude Code native tier mappings"
        rules = {"opencode": "A top-level OpenCode session", "devin": "A top-level Devin session",
                 "command-code": "A top-level Command Code session", "antigravity": "A top-level Antigravity CLI session",
                 "copilot": "A top-level Copilot CLI session", "claude": claude_rule}
        source = blocks_removed(NORMAL.read_text())
        for harness, relative in adapters.items():
            with self.subTest(harness=harness):
                path = BASE / relative
                self.assertFalse(path.is_symlink())
                self.assertEqual(blocks_removed(path.read_text()), source.replace(EMPTY_BLOCK, "") if harness == "devin" else source)
                text = path.read_text()
                if not switches[harness]:
                    self.assertIn("Delegation is blocked: this harness is disabled in harnesses.json", text)
                elif not bridge_enabled:
                    self.assertIn("native subagents directly", text)
                    self.assertIn("without bridge probes, fallback or lane registration", text)
                    self.assertNotIn("`pi-subagent-bridge` by default", text)
                    self.assertNotIn("`USR_DELEGATION=native`", text)
                    self.assertNotRegex(text, r"\bworker_(?:model_check|start|status|resume)\b")
                elif harness not in {"opencode", "devin", "command-code", "antigravity", "copilot"}:
                    self.assertIn("`pi-subagent-bridge` by default", text)
                for owner, rule in rules.items():
                    (self.assertIn if owner == harness and switches[harness] else self.assertNotIn)(rule, text)
                (self.assertIn if harness == "antigravity" and switches[harness] else self.assertNotIn)("Antigravity main:", text)
        for harness in MODELS:
            with self.subTest(harness=harness, profile="lean"):
                lean = CONTRACTS[harness]["lean"].read_text()
                self.assertEqual(blocks_removed(lean), blocks_removed(LEAN.read_text()))
                (self.assertIn if harness == "claude" and switches[harness] else self.assertNotIn)(claude_rule, lean)
                if not switches[harness]:
                    self.assertIn("this harness is disabled in harnesses.json", lean)
                elif bridge_enabled:
                    self.assertIn("`pi-subagent-bridge` by default", lean)
                    self.assertIn("`USR_DELEGATION=native`", lean)
                else:
                    self.assertIn("native subagents directly", lean)
                    self.assertIn("without bridge probes, fallback or lane registration", lean)
                    self.assertNotIn("`USR_DELEGATION=native`", lean)
                self.assertNotIn("A top-level OpenCode session", lean)

if __name__ == "__main__":
    unittest.main()
