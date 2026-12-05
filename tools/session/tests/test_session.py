#!/usr/bin/env python3
"""Session inspector reader and handoff tests."""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from typing import Any

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / "tools/session/session.py"
WORK = ROOT / ".work/tmp"
HARNESS_ENV = ("CLAUDE_CONFIG_DIR", "CODEX_HOME", "PI_CODING_AGENT_SESSION_DIR", "PI_CODING_AGENT_DIR",
               "XDG_DATA_HOME", "ANTIGRAVITY_HOME", "DEVIN_SESSIONS_DIR")


def jsonl(path: Path, *records: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(record) + "\n" for record in records))


class SessionTests(unittest.TestCase):
    def setUp(self) -> None:
        WORK.mkdir(parents=True, exist_ok=True)
        self.home = Path(tempfile.mkdtemp(dir=WORK, prefix="session-"))
        self.environment = {key: value for key, value in os.environ.items() if key not in HARNESS_ENV}
        self.environment["HOME"] = str(self.home)

    def tearDown(self) -> None:
        shutil.rmtree(self.home)

    def run_tool(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run([sys.executable, "-I", str(SCRIPT), *args, "--home", str(self.home)],
                              env=self.environment, text=True, capture_output=True)

    def inspect(self, agent: str, identifier: str) -> dict[str, Any]:
        result = self.run_tool("inspect", agent, identifier, "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def claude(self) -> Path:
        main = self.home / ".claude/projects/p/main1.jsonl"
        jsonl(main,
              {"type": "user", "sessionId": "main1", "cwd": "/repo", "timestamp": "t1",
               "message": {"role": "user", "content": "Fix it. token=ghp_abcdefghijklmnop"}},
              {"type": "assistant", "sessionId": "main1", "cwd": "/repo", "timestamp": "t2",
               "message": {"role": "assistant", "content": [
                   {"type": "text", "text": "Plan"},
                   {"type": "tool_use", "id": "call1", "name": "Bash", "input": {"command": "ls"}}]}},
              {"type": "user", "sessionId": "main1", "cwd": "/repo", "timestamp": "t3",
               "message": {"role": "user", "content": [
                   {"type": "tool_result", "tool_use_id": "call1", "content": "ok", "is_error": False}]}},
              {"type": "summary", "summary": "did work"})
        child = self.home / ".claude/projects/p/main1/subagents/agent-a1.jsonl"
        jsonl(child,
              {"type": "user", "sessionId": "main1", "cwd": "/repo", "agentId": "a1", "isSidechain": True,
               "message": {"role": "user", "content": "child work"}})
        return main

    def test_claude_records_ordered_events_and_lineage(self) -> None:
        self.claude()
        record = self.inspect("claude", "main1")
        self.assertEqual(record["session"]["workspace"], "/repo")
        self.assertEqual([event["kind"] for event in record["events"]],
                         ["message", "message", "tool_call", "tool_result", "summary"])
        self.assertEqual(record["events"][2]["tool"], "Bash")
        self.assertEqual(record["lineage"]["relation"], "root")
        child = self.inspect("claude", "agent-a1")
        self.assertEqual(child["lineage"], {"parent_id": "main1", "relation": "subagent", "agent_id": "a1"})

    def test_claude_code_mode_inner_calls_are_marked_as_script_calls(self) -> None:
        main = self.home / ".claude/projects/p/repl1.jsonl"
        jsonl(main,
              {"type": "assistant", "sessionId": "repl1", "cwd": "/repo", "timestamp": "t1",
               "message": {"role": "assistant", "content": [
                   {"type": "tool_use", "id": "toolu_outer", "name": "REPL", "input": {"code": "await $`ls`"}}]}},
              {"type": "assistant", "sessionId": "repl1", "cwd": "/repo", "timestamp": "t2", "isVirtual": True,
               "message": {"role": "assistant", "model": "<synthetic>", "content": [
                   {"type": "tool_use", "id": "repl_inner", "name": "Bash", "input": {"command": "ls"}}]}},
              {"type": "user", "sessionId": "repl1", "cwd": "/repo", "timestamp": "t3", "isVirtual": True,
               "message": {"role": "user", "content": [
                   {"type": "tool_result", "tool_use_id": "repl_inner", "content": "", "is_error": False}]}},
              {"type": "user", "sessionId": "repl1", "cwd": "/repo", "timestamp": "t4",
               "message": {"role": "user", "content": [
                   {"type": "tool_result", "tool_use_id": "toolu_outer", "content": "a b", "is_error": False}]}})
        events = self.inspect("claude", "repl1")["events"]
        self.assertEqual([(event["kind"], event.get("tool"), event.get("origin")) for event in events],
                         [("tool_call", "REPL", None), ("tool_call", "Bash", "script"),
                          ("tool_result", None, "script"), ("tool_result", None, None)])
        draft = self.run_tool("handoff", "claude", "repl1")
        self.assertEqual(draft.returncode, 0, draft.stderr)
        self.assertIn("- `REPL`: ", draft.stdout)
        self.assertIn("- `Bash` (inside a script): ", draft.stdout)
        self.assertIn("- reported (inside a script)", draft.stdout)
        self.assertIn("- reported: a b", draft.stdout)

    def test_real_code_mode_transcript_with_interrupted_and_completed_scripts(self) -> None:
        main = self.home / ".claude/projects/p/cm1.jsonl"
        main.parent.mkdir(parents=True)
        shutil.copy(Path(__file__).parent / "fixtures/claude-code-mode.jsonl", main)
        events = self.inspect("claude", "cm1")["events"]
        calls = [(event.get("tool"), event.get("origin")) for event in events if event["kind"] == "tool_call"]
        self.assertEqual({tool for tool, origin in calls if origin is None}, {"REPL", "Poll"})
        self.assertIn(("Write", "script"), calls)
        self.assertIn(("Bash", "script"), calls)
        sleep = next(i for i, event in enumerate(events) if event.get("origin") == "script" and "sleep 117" in event.get("text", ""))
        self.assertEqual(events[sleep + 1]["status"], "error")
        self.assertEqual(events[sleep + 1]["origin"], "script")
        self.assertIn("Still running when the code stopped", events[sleep + 1]["text"])
        self.assertTrue(any(event.get("text") == "[Request interrupted by user for tool use]" for event in events))
        self.assertTrue(events[-1]["text"].startswith("LIFECYCLE-3-DONE one"))
        draft = self.run_tool("handoff", "claude", "cm1")
        self.assertEqual(draft.returncode, 0, draft.stderr)
        self.assertIn("- `Bash` (inside a script): ", draft.stdout)
        self.assertIn("- error (inside a script): Still running when the code stopped", draft.stdout)

    def test_codex_records_tool_calls_and_extent(self) -> None:
        path = self.home / ".codex/sessions/2026/01/01/rollout-2026-01-01-codex1.jsonl"
        jsonl(path,
              {"type": "session_meta", "payload": {"id": "codex1", "session_id": "codex1", "cwd": "/repo",
                                                    "parent_thread_id": None}},
              {"type": "response_item", "payload": {"type": "message", "role": "user",
                                                     "content": [{"type": "input_text", "text": "Fix"}]}},
              {"type": "response_item", "payload": {"type": "function_call", "name": "exec", "call_id": "c1",
                                                     "arguments": "{\"cmd\":\"ls\"}"}},
              {"type": "response_item", "payload": {"type": "function_call_output", "call_id": "c1", "output": "ok"}})
        record = self.inspect("codex", "codex1")
        self.assertEqual(record["session"]["workspace"], "/repo")
        self.assertEqual(record["session"]["extent"]["records"], 4)
        self.assertEqual([event["kind"] for event in record["events"]], ["message", "tool_call", "tool_result"])
        self.assertEqual(record["events"][1]["text"], '{"cmd": "ls"}')

    def test_pi_records_tool_parts(self) -> None:
        path = self.home / ".pi/agent/sessions/p/2026-01-01_pi1.jsonl"
        jsonl(path,
              {"type": "session", "id": "pi1", "cwd": "/repo", "parentSession": None},
              {"type": "message", "timestamp": "t1", "message": {"role": "user",
                                                                  "content": [{"type": "text", "text": "Fix"}]}},
              {"type": "message", "message": {"role": "assistant", "content": [
                  {"type": "text", "text": "Plan"},
                  {"type": "toolCall", "id": "c1", "name": "bash", "arguments": {"command": "ls"}},
                  {"type": "toolResult", "toolCallId": "c1", "content": "ok"}]}})
        record = self.inspect("pi", "pi1")
        self.assertEqual([event["kind"] for event in record["events"]],
                         ["message", "message", "tool_call", "tool_result"])
        self.assertEqual(record["session"]["workspace"], "/repo")

    def test_opencode_reads_sqlite_messages_and_parent(self) -> None:
        path = self.home / ".local/share/opencode/opencode.db"
        path.parent.mkdir(parents=True)
        with sqlite3.connect(path) as db:
            db.executescript("create table session_v2(id text, directory text, parent_id text, time_updated integer); "
                             "create table session_message(id text, session_id text, type text, seq integer, data text); "
                             "create table session_part(message_id text, ordinal integer, type text, data text);")
            db.execute("insert into session_v2 values(?,?,?,?)", ("child", "/repo/.work/wt/a", "main", 1))
            db.execute("insert into session_message values(?,?,?,?,?)",
                       ("m1", "child", "user", 1, json.dumps({"text": "Fix"})))
            db.execute("insert into session_message values(?,?,?,?,?)",
                       ("m2", "child", "assistant", 2, json.dumps({"time": {"created": "t1"}})))
            db.execute("insert into session_part values(?,?,?,?)",
                       ("m2", 0, "text", json.dumps({"type": "text", "text": "Plan"})))
            db.execute("insert into session_part values(?,?,?,?)",
                       ("m2", 1, "tool", json.dumps({"type": "tool", "name": "shell", "callID": "c1",
                                                     "state": {"status": "completed", "input": {"command": "ls"},
                                                               "output": "ok"}})))
        record = self.inspect("opencode", "child")
        self.assertEqual(record["session"]["workspace"], "/repo/.work/wt/a")
        self.assertEqual(record["lineage"], {"parent_id": "main", "relation": "child", "agent_id": None})
        self.assertEqual([event["kind"] for event in record["events"]],
                         ["message", "message", "tool_call", "tool_result"])

    def test_devin_uses_transcript_and_database_metadata(self) -> None:
        transcript = self.home / ".local/share/devin/cli/transcripts/devin1.json"
        transcript.parent.mkdir(parents=True)
        transcript.write_text(json.dumps({
            "session_id": "devin1",
            "steps": [
                {"source": "user", "message": "Fix", "timestamp": "t1"},
                {"source": "agent", "message": "Plan", "timestamp": "t2",
                 "tool_calls": [{"function_name": "exec", "arguments": {"command": "ls"}, "tool_call_id": "c1"}],
                 "observation": {"results": [{"source_call_id": "c1", "content": "ok"}]}},
            ],
        }))
        database = self.home / ".local/share/devin/cli/sessions.db"
        with sqlite3.connect(database) as db:
            db.executescript("create table sessions(id text, working_directory text, last_activity_at integer);")
            db.execute("insert into sessions values(?,?,?)", ("devin1", "/repo", 1))
        record = self.inspect("devin", "devin1")
        self.assertEqual(record["session"]["workspace"], "/repo")
        self.assertEqual([event["kind"] for event in record["events"]],
                         ["message", "message", "tool_call", "tool_result"])
        self.assertEqual(record["session"]["extent"]["steps"], 2)

    def test_devin_database_follows_the_main_chain(self) -> None:
        database = self.home / ".local/share/devin/cli/sessions.db"
        database.parent.mkdir(parents=True)
        with sqlite3.connect(database) as db:
            db.executescript("create table sessions(id text, working_directory text, last_activity_at integer, main_chain_id integer); "
                             "create table message_nodes(session_id text, node_id integer, parent_node_id integer, chat_message text);")
            db.execute("insert into sessions values(?,?,?,?)", ("devin-db", "/repo", 1, 3))
            messages = [
                (1, None, {"message_id": "m1", "role": "system", "content": "You are powered by SWE-2.1 Low."}),
                (2, 1, {"message_id": "m2", "role": "user", "content": "Use the scout."}),
                (3, 2, {"message_id": "m3", "role": "assistant", "content": "scout result",
                        "tool_calls": [{"name": "run_subagent", "arguments": {"profile": "usr-scout"}}]}),
                (4, 2, {"message_id": "branch", "role": "assistant", "content": "abandoned branch"}),
            ]
            for node, parent, message in messages:
                db.execute("insert into message_nodes values(?,?,?,?)", ("devin-db", node, parent, json.dumps(message)))
        record = self.inspect("devin", "devin-db")
        self.assertEqual(record["session"]["extent"]["messages"], 3)
        self.assertEqual(record["session"]["extent"]["main_chain_id"], 3)
        self.assertNotIn("abandoned branch", [event.get("text") for event in record["events"]])
        self.assertEqual(record["events"][-1]["tool"], "run_subagent")

    def test_antigravity_reads_transcript_and_subagent_registry(self) -> None:
        transcript = self.home / ".gemini/antigravity-cli/brain/agy1/.system_generated/logs/transcript_full.jsonl"
        jsonl(transcript,
              {"type": "USER_INPUT", "source": "USER_EXPLICIT", "content": "Fix", "created_at": "t1"},
              {"type": "PLANNER_RESPONSE", "source": "MODEL", "content": "Plan",
               "tool_calls": [{"name": "run_command", "args": {"CommandLine": "ls"}}]},
              {"type": "TOOL_RESPONSE", "content": "ok"})
        registry = self.home / ".gemini/antigravity-cli/brain/parent/.system_generated/subagents/agy1.json"
        registry.parent.mkdir(parents=True)
        registry.write_text(json.dumps({"conversationId": "agy1"}))
        record = self.inspect("antigravity", "agy1")
        self.assertEqual(record["lineage"], {"parent_id": "parent", "relation": "subagent", "agent_id": None})
        self.assertEqual([event["kind"] for event in record["events"]],
                         ["message", "message", "tool_call", "tool_result"])
        self.assertIn("workspace not recorded", record["unknowns"])

    def test_trailing_blank_lines_do_not_hide_a_malformed_final_record(self) -> None:
        main = self.claude()
        main.write_text(main.read_text() + "{not json\n\n")
        record = self.inspect("claude", "main1")
        self.assertEqual(record["session"]["extent"]["malformed_lines"], 1)
        self.assertIs(record["session"]["extent"]["trailing_incomplete"], True)

    def test_missing_mismatched_and_invalid_ids_fail_explicitly(self) -> None:
        self.claude()
        missing = self.run_tool("inspect", "claude", "missing")
        self.assertEqual(missing.returncode, 1)
        self.assertIn("no claude session", missing.stderr)
        invalid = self.run_tool("inspect", "claude", "../main1")
        self.assertEqual(invalid.returncode, 2)
        self.assertIn("invalid session ID", invalid.stderr)
        unknown = self.run_tool("inspect", "unknown", "main1")
        self.assertEqual(unknown.returncode, 2)

    def test_malformed_database_fails_without_a_traceback(self) -> None:
        path = self.home / ".local/share/opencode/opencode.db"
        path.parent.mkdir(parents=True)
        sqlite3.connect(path).close()
        result = self.run_tool("inspect", "opencode", "missing")
        self.assertEqual(result.returncode, 1)
        self.assertIn("session-inspect:", result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def test_handoff_redacts_and_writes_a_private_new_file(self) -> None:
        self.claude()
        output = self.home / "private" / "handoff.md"
        result = self.run_tool("handoff", "claude", "main1", "--output", str(output))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(output))
        text = output.read_text()
        self.assertIn("# Session handoff: claude main1", text)
        self.assertIn("## Next action", text)
        self.assertNotIn("ghp_abcdefghijklmnop", text)
        self.assertEqual(output.stat().st_mode & 0o777, 0o600)
        self.assertEqual(output.parent.stat().st_mode & 0o777, 0o700)
        again = self.run_tool("handoff", "claude", "main1", "--output", str(output))
        self.assertEqual(again.returncode, 1)
        self.assertIn("refusing to overwrite", again.stderr)

    def test_help_and_version_carry_the_owned_footer(self) -> None:
        bare = subprocess.run([sys.executable, "-I", str(SCRIPT)], text=True, capture_output=True)
        self.assertEqual(bare.returncode, 0)
        self.assertIn("usage: session-inspect", bare.stdout)
        help_result = subprocess.run([sys.executable, "-I", str(SCRIPT), "--help"], text=True, capture_output=True)
        self.assertEqual(help_result.returncode, 0)
        self.assertIn("Examples:", help_result.stdout)
        self.assertIn("Maintained by Joshua Li: https://github.com/joshuarli/usr", help_result.stdout)
        version = subprocess.run([sys.executable, "-I", str(SCRIPT), "--version"], text=True, capture_output=True)
        self.assertEqual(version.returncode, 0)
        self.assertIn("session-inspect 1", version.stdout)


if __name__ == "__main__":
    unittest.main()
