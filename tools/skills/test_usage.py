#!/usr/bin/env python3
from __future__ import annotations

import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

Record = dict[str, Any]

ROOT = Path(__file__).resolve().parents[2]
TOOL = ROOT / "tools/skills/usage.py"


def jsonl(path: Path, *records: Record) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(r) + "\n" for r in records))


def user(text: str) -> Record:
    return {"type": "user", "message": {"role": "user", "content": text}}


def assistant(text: str = "", skill: str | None = None) -> Record:
    content: list[Record] = [{"type": "text", "text": text}] if text else []
    if skill: content.append({"type": "tool_use", "name": "Skill", "input": {"skill": skill}})
    return {"type": "assistant", "message": {"role": "assistant", "content": content}}


def codex(cwd: str, *items: Record) -> list[Record]:
    return [{"type": "session_meta", "payload": {"cwd": cwd}}, *({"type": "response_item", "payload": i} for i in items)]


def codex_user(text: str) -> Record:
    return {"type": "message", "role": "user", "content": [{"type": "input_text", "text": text}]}


def bash(command: str) -> Record:
    return {"type": "tool_use", "name": "Bash", "input": {"command": command}}


class UsageTest(unittest.TestCase):
    def setUp(self) -> None:
        scratch = ROOT / ".work/tmp"; scratch.mkdir(parents=True, exist_ok=True)
        self.home = Path(tempfile.mkdtemp(dir=scratch, prefix="usage-"))
        listing = codex_user("<skills_instructions> skills/do/SKILL.md skills/review/SKILL.md </skills_instructions>")
        rename = "fastermod -S old new notes.md --apply; sed -i '' 's/a/b/' one.md; for d in fastermod sed; do echo $d; done"
        mixed = assistant("Plan ready.", skill="do")
        mixed["message"]["content"].append(bash(rename))
        jsonl(self.home / ".claude/projects/p/a.jsonl",
              user("Fix it. I'm going to sleep, don't stop until it is done."),
              mixed,
              assistant("**Needs you:** whether I should keep going."),
              user("<command-message>yea</command-message>\n<command-name>/yea</command-name>"),
              assistant("Done."))
        jsonl(self.home / ".claude/projects/p/a/subagents/agent-1.jsonl", assistant(skill="do"), user("<command-name>/yea</command-name>"))
        malformed = assistant("It parses.")
        malformed["message"]["content"].append({"type": "tool_use", "name": "Bash", "input": "not-a-mapping"})
        jsonl(self.home / ".claude/projects/p/b.jsonl", user("What does this do?"), malformed, user("continue"))
        jsonl(self.home / ".codex/sessions/2026/11/16/rollout-1.jsonl", *codex("/r", listing, codex_user("$sleep then fix"),
              {"type": "function_call", "name": "exec", "arguments": json.dumps({"cmd": "cat ~/.agents/skills/review/SKILL.md"})},
              {"type": "custom_tool_call", "name": "exec", "input": 'const r=await tools.exec_command({cmd:"fastermod --literal \'a\' \'b\' t.py --apply",workdir:"/r"})'},
              {"type": "function_call", "name": "exec", "arguments": json.dumps({"cmd": "sed -i '' 's/c/d/' t.txt"})}))
        jsonl(self.home / ".codex/sessions/2026/11/16/rollout-2.jsonl", *codex("/r/.work/wt/lane", listing,
              {"type": "function_call", "name": "exec", "arguments": json.dumps({"cmd": "cat skills/do/SKILL.md"})},
              {"type": "function_call", "name": "exec", "arguments": json.dumps({"cmd": "fastermod -S old new child.md --apply"})}))

    def tearDown(self) -> None:
        shutil.rmtree(self.home)

    def run_tool(self, command: str, *args: str) -> Record:
        result = subprocess.run([sys.executable, "-I", str(TOOL), command, *args, "--json"], env={**os.environ, "HOME": str(self.home)}, capture_output=True, text=True, check=True)
        return json.loads(result.stdout)

    def test_codex_native_child_in_primary_checkout_counts_only_in_tools(self) -> None:
        meta, call = codex("/r", {"type": "function_call", "arguments": json.dumps({
            "cmd": "cat skills/do/SKILL.md\nfastermod -F old new --apply",
        })})
        meta["payload"]["parent_thread_id"] = "parent"
        jsonl(self.home / ".codex/sessions/native-child.jsonl", meta, call)
        loads = self.run_tool("loads")
        self.assertEqual(loads["sessions"]["codex"], 1)
        self.assertEqual({row["skill"]: row for row in loads["skills"]}["do"]["codex"], 0)
        self.assertEqual(self.run_tool("tools", "fastermod")["tools"][0]["codex"], 3)

    def test_codex_commands_preserve_newlines_and_quotes(self) -> None:
        script = 'fastermod -F "old text" "new text" --apply\nsh sync check --changed'
        jsonl(self.home / ".codex/sessions/multiline.jsonl", *codex("/r", {
            "type": "custom_tool_call",
            "name": "exec",
            "input": f"const result = await tools.exec_command({{cmd: {json.dumps(script)}}})",
        }))
        rows = {row["tool"]: row for row in self.run_tool("tools", "fastermod", "sync")["tools"]}
        self.assertEqual(rows["fastermod"]["flags"], {"-S": 2, "--apply": 4, "--literal": 1, "-F": 1})
        self.assertEqual(rows["sync"]["flags"], {"--changed": 1})
        self.assertEqual(rows["sync"]["codex"], 1)

    def test_case_1_claude_repl_skill_calls_count_as_loads(self) -> None:
        repl = assistant("Loading.")
        repl["message"]["content"].append({"type": "tool_use", "name": "REPL", "input": {"code": 'await tools.Skill({skill: "review"});\nawait tools.Skill({skill: "sleep"})'}})
        jsonl(self.home / ".claude/projects/p/repl.jsonl", user("go"), repl)
        rows = {row["skill"]: row for row in self.run_tool("loads")["skills"]}
        self.assertEqual((rows["review"]["claude"], rows["sleep"]["claude"]), (1, 1))

    def test_case_2_claude_repl_code_commands_count_as_tool_calls(self) -> None:
        repl = assistant("Working.")
        code = "const a = await $`fastermod -F old new --apply && sed -i '' s/a/b/ f.md`;\nawait tools.Bash({command: \"fastermod -S x y --apply\"});"
        repl["message"]["content"].append({"type": "tool_use", "name": "REPL", "input": {"code": code}})
        jsonl(self.home / ".claude/projects/p/repl.jsonl", user("go"), repl)
        rows = {row["tool"]: row for row in self.run_tool("tools", "fastermod", "sed")["tools"]}
        self.assertEqual((rows["fastermod"]["claude"], rows["sed"]["claude"]), (3, 2))
        self.assertEqual(rows["fastermod"]["flags"]["-F"], 1)

    def test_case_3_codex_backtick_cmd_is_matched(self) -> None:
        jsonl(self.home / ".codex/sessions/backtick.jsonl", *codex("/r", {
            "type": "custom_tool_call",
            "name": "exec",
            "input": "const r = await tools.exec_command({cmd: `fastermod -F a b --apply\nsed -i '' s/a/b/ t.md \\`date\\``, workdir: \"/r\"})",
        }))
        rows = {row["tool"]: row for row in self.run_tool("tools", "fastermod", "sed")["tools"]}
        self.assertEqual((rows["fastermod"]["codex"], rows["sed"]["codex"]), (3, 2))

    def test_case_4_claude_subagents_load_only_with_include_children(self) -> None:
        jsonl(self.home / ".claude/projects/p/a/subagents/agent-2.jsonl", assistant(skill="review"))
        (self.home / ".claude/projects/p/a/subagents/agent-2.meta.json").write_text("{}")
        default = self.run_tool("loads")
        self.assertEqual(default["sessions"]["claude"], 2)
        self.assertEqual({row["skill"]: row for row in default["skills"]}["review"]["claude"], 0)
        children = self.run_tool("loads", "--include-children")
        self.assertEqual(children["sessions"]["claude"], 4)
        rows = {row["skill"]: row for row in children["skills"]}
        self.assertEqual((rows["review"]["claude"], rows["do"]["claude"]), (1, 2))

    def test_case_5_tools_count_claude_subagent_commands(self) -> None:
        child = assistant("Child.")
        child["message"]["content"].append(bash("fastermod -F a b --apply"))
        jsonl(self.home / ".claude/projects/p/a/subagents/agent-2.jsonl", child)
        self.assertEqual(self.run_tool("tools", "fastermod")["tools"][0]["claude"], 2)

    def test_case_6_include_children_is_for_loads_only(self) -> None:
        result = subprocess.run([sys.executable, "-I", str(TOOL), "stalls", "--include-children"], env={**os.environ, "HOME": str(self.home)}, capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn("--include-children", result.stderr)

    def test_resumed_session_counts_only_recent_events(self) -> None:
        now = datetime.now(timezone.utc)
        old = now - timedelta(days=5)
        old_items = [{"timestamp": old.isoformat().replace("+00:00", "Z"), **item} for item in codex(
            "/r", codex_user("$todo"), {"type": "function_call", "arguments": json.dumps({"cmd": "fastermod -F old new"})}
        )]
        recent_item = {"timestamp": now.isoformat().replace("+00:00", "Z"), "type": "response_item", "payload": codex_user("$cleanup")}
        store = self.home / ".codex/sessions"
        jsonl(store / "resumed.jsonl", *old_items, recent_item)
        jsonl(store / "retouched.jsonl", *old_items)
        loads = self.run_tool("loads", "--days", "4")
        rows = {row["skill"]: row for row in loads["skills"]}
        self.assertEqual(loads["sessions"]["codex"], 2)
        self.assertEqual(rows["cleanup"]["codex"], 1)
        self.assertEqual(rows["todo"]["codex"], 0)
        self.assertEqual(self.run_tool("tools", "fastermod", "--days", "4")["tools"][0]["codex"], 2)

    def test_codex_empty_continuations_count_separately_from_stalls(self) -> None:
        def event(kind: str, turn_id: str) -> Record:
            return {"type": "event_msg", "payload": {"type": kind, "turn_id": turn_id}}

        def response(payload: Record) -> Record:
            return {"type": "response_item", "payload": payload}

        def reply(text: str) -> Record:
            return response({"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": text}]})

        def continuation(turn_id: str, *activity: Record) -> list[Record]:
            return [event("task_started", turn_id), response(codex_user("continue")), *activity, event("task_complete", turn_id)]

        old = (datetime.now(timezone.utc) - timedelta(days=5)).isoformat()
        meta, grant = codex("/r", codex_user("Don't stop until it is done."))
        grant["timestamp"] = old
        jsonl(self.home / ".codex/sessions/continued.jsonl", meta, grant,
              *continuation("empty-1"),
              *continuation("empty-2"),
              *continuation("tool", response({"type": "function_call", "name": "exec"})),
              event("task_started", "aborted"), response(codex_user("continue")), event("turn_aborted", "aborted"),
              event("task_started", "incomplete"), response(codex_user("continue")),
              *continuation("reply", reply("Waiting for your approval.")),
              *continuation("finish", reply("Done.")))
        report = self.run_tool("stalls", "--days", "4")
        self.assertEqual(report["empty_continuations"], {"codex": 2})
        stops = [stop["stop"] for stop in report["stops"] if stop["harness"] == "codex"]
        self.assertEqual(stops, ["Waiting for your approval."])

    def test_loads_count_parent_sessions_and_ignore_codex_listing(self) -> None:
        report = self.run_tool("loads")
        self.assertEqual(report["sessions"], {"claude": 2, "codex": 1})
        rows = {r["skill"]: r for r in report["skills"]}
        self.assertEqual((rows["do"]["claude"], rows["do"]["codex"]), (1, 0))
        self.assertEqual((rows["review"]["claude"], rows["review"]["codex"]), (0, 1))
        self.assertEqual((rows["yea"]["claude"], rows["yea"]["mode"]), (1, "explicit"))
        self.assertEqual(rows["sleep"]["codex"], 1)

    def test_stalls_report_stops_after_granted_authority(self) -> None:
        report = self.run_tool("stalls")
        self.assertEqual((report["authority_granted"], report["restopped_after_authority"], report["sessions_with_nudge"]), (1, 1, 2))
        [stop] = report["stops"]
        self.assertIn("whether I should keep going", stop["stop"])
        self.assertTrue(stop["path"].endswith("a.jsonl"))

    def test_context_reset_summary_is_not_a_stop_after_authority(self) -> None:
        summary = "This session is being continued from a previous conversation that ran out of context. The user said: don't stop until the campaign is done."
        jsonl(self.home / ".claude/projects/p/reset.jsonl", user("Keep going until the campaign is done."), assistant("Working; lanes are running."), user(summary), assistant("Resuming the campaign."))
        report = self.run_tool("stalls")
        self.assertEqual(report["authority_granted"], 2)
        self.assertEqual([stop["path"] for stop in report["stops"] if stop["path"].endswith("reset.jsonl")], [])

    def test_tools_counts_invocations_ignores_mentions_and_collects_flags(self) -> None:
        result = subprocess.run([sys.executable, "-I", str(TOOL), "tools", "fastermod", "sed", "--json"],
                                env={**os.environ, "HOME": str(self.home)}, capture_output=True, text=True, check=True)
        report = json.loads(result.stdout)
        rows = {r["tool"]: r for r in report["tools"]}
        self.assertEqual((rows["fastermod"]["claude"], rows["fastermod"]["codex"]), (1, 2))
        self.assertEqual((rows["sed"]["claude"], rows["sed"]["codex"]), (1, 1))
        self.assertEqual(rows["fastermod"]["calls"], 3)
        self.assertEqual(rows["fastermod"]["sessions"], 3)
        self.assertEqual(rows["fastermod"]["flags"], {"-S": 2, "--apply": 3, "--literal": 1})
        self.assertEqual(self.run_tool("loads")["sessions"], {"claude": 2, "codex": 1})

    def assert_harness(self, harness: str) -> None:
        loads = self.run_tool("loads")
        self.assertEqual(loads["sessions"][harness], 1)
        rows = {row["skill"]: row for row in loads["skills"]}
        self.assertEqual(rows["review"][harness], 1)
        self.assertEqual(rows["sleep"][harness], 1)
        self.assertEqual(rows["do"][harness], 0)
        report = self.run_tool("stalls")
        self.assertEqual(sum(stop["harness"] == harness for stop in report["stops"]), 1)
        result = subprocess.run([sys.executable, "-I", str(TOOL), "tools", "fastermod", "--json"], env={**os.environ, "HOME": str(self.home)}, capture_output=True, text=True, check=True)
        self.assertEqual(json.loads(result.stdout)["tools"][0][harness], 2)

    def test_opencode(self) -> None:
        path = self.home / ".local/share/opencode/opencode.db"
        path.parent.mkdir(parents=True)
        with sqlite3.connect(path) as db:
            db.executescript("create table session_v2(id text, directory text, parent_id text, time_updated integer); create table session_message(id text, session_id text, type text, seq integer, data text, time_created integer); create table session_part(message_id text, ordinal integer, type text, data text);")
            for sid, cwd, parent in (("main", "/repo", None), ("child", "/repo/.work/wt/a", "main")):
                db.execute("insert into session_v2 values(?,?,?,?)", (sid, cwd, parent, 9999999999999))
                items = [("user", {"text": "don't stop until it is done $sleep"}), ("assistant", {"content": []}), ("assistant", {"content": []}), ("user", {"text": "continue"})]
                for i, (kind, data) in enumerate(items):
                    mid = sid + str(i)
                    db.execute("insert into session_message values(?,?,?,?,?,?)", (mid, sid, kind, i, json.dumps(data), 9999999999999))
                    if i == 1:
                        for j, part in enumerate([{"type": "tool", "name": "read", "state": {"input": {"path": "skills/" + ("review" if sid == "main" else "do") + "/SKILL.md"}}}, {"type": "tool", "name": "shell", "state": {"input": {"command": "fastermod --apply a b"}}}]):
                            db.execute("insert into session_part values(?,?,?,?)", (mid, j, part["type"], json.dumps(part)))
                    if i == 2:
                        db.execute("insert into session_part values(?,?,?,?)", (mid, 0, "text", json.dumps({"type": "text", "text": "Proceed?"})))
        self.assert_harness("opencode")

    def test_devin(self) -> None:
        path = self.home / ".local/share/devin/cli/sessions.db"
        path.parent.mkdir(parents=True)
        with sqlite3.connect(path) as db:
            db.executescript("create table sessions(id text, working_directory text, last_activity_at integer, main_chain_id integer); create table message_nodes(session_id text, node_id integer, parent_node_id integer, chat_message text, created_at integer);")
            for sid, cwd in (("main", "/repo"), ("child", "/repo/.work/wt/a")):
                db.execute("insert into sessions values(?,?,?,?)", (sid, cwd, 9999999999, 3))
                messages = [{"role": "user", "content": "don't stop until it is done $sleep"}, {"role": "assistant", "content": "", "tool_calls": [{"name": "read", "arguments": {"path": "skills/" + ("review" if sid == "main" else "do") + "/SKILL.md"}}, {"name": "exec", "arguments": {"command": "fastermod --apply a b"}}]}, {"role": "assistant", "content": "Proceed?"}, {"role": "user", "content": "continue"}]
                db.executemany("insert into message_nodes values(?,?,?,?,?)", [(sid, i, i - 1 if i else None, json.dumps(m), 9999999999) for i, m in enumerate(messages)])
        self.assert_harness("devin")

    def test_pi(self) -> None:
        for name, cwd, skill in (("main", "/repo", "review"), ("child", "/repo/.work/wt/a", "do")):
            jsonl(self.home / ".pi/agent/sessions/project" / (name + ".jsonl"), {"type": "session", "cwd": cwd},
                  {"type": "message", "message": {"role": "user", "content": [{"type": "text", "text": "don't stop until it is done $sleep @cleanup but not @do/x.md or @todo.md"}]}},
                  {"type": "message", "message": {"role": "assistant", "content": [{"type": "toolCall", "name": "read", "arguments": {"path": "skills/" + skill + "/SKILL.md"}}, {"type": "toolCall", "name": "bash", "arguments": {"command": "fastermod --apply a b"}}, {"type": "text", "text": "Proceed?"}]}},
                  {"type": "message", "message": {"role": "user", "content": [{"type": "text", "text": "continue"}]}})
        self.assert_harness("pi")
        rows = {row["skill"]: row for row in self.run_tool("loads")["skills"]}
        self.assertEqual((rows["cleanup"]["pi"], rows["todo"]["pi"]), (1, 0))

    def test_antigravity(self) -> None:
        brain = self.home / ".gemini/antigravity-cli/brain"
        for name, skill in (("main", "review"), ("child", "do")):
            first = {"type": "USER_INPUT", "source": "USER_EXPLICIT", "content": "don't stop until it is done $sleep"} if name == "main" else {"type": "SYSTEM_MESSAGE", "source": "SYSTEM", "content": "sender=main"}
            jsonl(brain / name / ".system_generated/logs/transcript_full.jsonl", first,
                  {"type": "PLANNER_RESPONSE", "source": "MODEL", "tool_calls": [{"name": "read_file", "args": {"Path": "skills/" + skill + "/SKILL.md"}}, {"name": "run_command", "args": {"CommandLine": "fastermod --apply a b"}}]},
                  {"type": "PLANNER_RESPONSE", "source": "MODEL", "content": "Proceed?"},
                  {"type": "USER_INPUT", "source": "USER_EXPLICIT", "content": "continue"})
        registry = brain / "main/.system_generated/subagents/child.json"
        registry.parent.mkdir(parents=True)
        registry.write_text(json.dumps({"conversationId": "child"}))
        (registry.parent / "broken.json").write_text("{not json")
        (registry.parent / "list.json").write_text("[]")
        self.assert_harness("antigravity")


if __name__ == "__main__":
    unittest.main()
