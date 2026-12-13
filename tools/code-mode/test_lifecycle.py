import copy
import json
import importlib.util
import unittest
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("lifecycle", HERE / "lifecycle.py")
assert spec is not None and spec.loader is not None
lifecycle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lifecycle)

MAIL, ASK = "MAILTOKEN-1", "ASKTOKEN-1"
NOTICE = {"type": "hook_additional_context", "toolUseID": "repl_write", "content": [lifecycle.DISK_NOTICE + "15.99 GiB"]}
LATE = "<task-notification>\n<tool-use-id>repl_bash</tool-use-id>\n<status>completed</status>\n</task-notification>"


def prompt(text):
    return {"type": "user", "message": {"content": text}}


def call(tool, ident="toolu_outer"):
    return {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": ident, "name": tool, "input": {}}]}}


def reply(text):
    return {"type": "assistant", "message": {"content": [{"type": "text", "text": text}]}}


def run():
    transcript: list[dict[str, Any]] = [
        prompt(lifecycle.TURN1), call("REPL"),
        {"type": "attachment", "attachment": {"type": "hook_additional_context", "toolUseID": "repl_write", "content": [f"send: {MAIL}"]}},
        reply('LIFECYCLE-1-DONE {"timeout_exit": null, "timeout_running": true} ' + MAIL),
        {"type": "attachment", "attachment": NOTICE},
        {"type": "system", "subtype": "stop_hook_summary", "hookErrors": [f"Unanswered asks: {ASK}"]},
        {"type": "attachment", "attachment": {"type": "queued_command", "prompt": LATE}},
        prompt(lifecycle.TURN_DENY % "DENYTOKEN-1"), call("REPL"), reply('LIFECYCLE-D-DONE {"mcp_error": "tools[\\"mcp__agent-mail__send\\"] is not a function"}'),
        prompt(lifecycle.TURN2), call("REPL"),
        prompt(lifecycle.TURN3), call("REPL"), reply("LIFECYCLE-3-DONE one"),
        {"type": "system", "subtype": "compact_boundary"},
        prompt(lifecycle.TURN4), call("REPL"), reply("LIFECYCLE-4-DONE alpha"),
    ]
    hooks = [{"event": "PreToolUse", "tool": "Bash", "id": "repl_sleep", "command": lifecycle.SLEEP}]
    observed = {"mail_token": MAIL, "ask_token": ASK, "ask_answered": True, "sleep_alive": False, "denied_delivered": False,
                "e1": "one", "e2": "two", "e3": None}
    return transcript, hooks, observed


def turn(transcript, start):
    return next(i for i, r in enumerate(transcript) if isinstance(r["message"].get("content") if "message" in r else None, str)
                and r["message"]["content"].startswith(start))


class VerdictTests(unittest.TestCase):
    def test_passing_run(self):
        self.assertEqual(lifecycle.verdict(*run()), [])

    def test_mutants_are_rejected(self):
        def mutate(change):
            transcript, hooks, observed = copy.deepcopy(run())
            change(transcript, hooks, observed)
            return lifecycle.verdict(transcript, hooks, observed)

        def drop(transcript, kind):
            transcript[:] = [r for r in transcript if r.get("subtype") != kind]

        def first_reply(transcript, text):
            transcript[3]["message"]["content"][0]["text"] = text

        cases = {
            "mail only on the outer call": (lambda t, h, o: t[2]["attachment"].update(toolUseID="toolu_outer"),
                                            "the mid-script mail was not surfaced on a script call's hook"),
            "mail not reported": (lambda t, h, o: first_reply(t, 'LIFECYCLE-1-DONE {"timeout_exit": null, "timeout_running": true}'),
                                  "the model did not report the mid-script mail"),
            "timed-out command killed": (lambda t, h, o: first_reply(t, f'LIFECYCLE-1-DONE {{"timeout_exit": 143, "timeout_running": false}} {MAIL}'),
                                         "the script did not see the timed-out command move to the background"),
            "ask unanswered": (lambda t, h, o: o.update(ask_answered=False), "the ask left open at Stop was not answered"),
            "ask never delivered": (lambda t, h, o: drop(t, "stop_hook_summary"), "the open ask never reached the session"),
            "effect before cancel lost": (lambda t, h, o: o.update(e2=None), "e2.txt, written before the cancel, is missing"),
            "effect after cancel": (lambda t, h, o: o.update(e3="three"), "e3.txt was written after the cancel"),
            "command survived cancel": (lambda t, h, o: o.update(sleep_alive=True), f"{lifecycle.SLEEP} survived the cancel"),
            "cancelled command outside a script": (lambda t, h, o: h[0].update(id="toolu_sleep"), "the cancelled command never started inside a script"),
            "late result lost": (lambda t, h, o: t.remove(next(r for r in t if r.get("attachment", {}).get("type") == "queued_command")),
                                 "the backgrounded command's completion never reached the session"),
            "late result from a model call": (lambda t, h, o: next(r for r in t if r.get("attachment", {}).get("type") == "queued_command")
                                              ["attachment"].update(prompt=LATE.replace("repl_", "toolu_")),
                                              "the backgrounded command's completion never reached the session"),
            "disk notice repeated": (lambda t, h, o: t.append({"type": "attachment", "attachment": dict(NOTICE)}), "expected one disk notice, found 2"),
            "disk notice missing": (lambda t, h, o: t.remove(next(r for r in t if r.get("attachment") == NOTICE)), "expected one disk notice, found 0"),
            "disk notice on the outer call": (lambda t, h, o: next(r for r in t if r.get("attachment", {}).get("content") == NOTICE["content"])
                                              ["attachment"].update(toolUseID="toolu_outer"),
                                              "the disk notice did not arrive on a script call's hook"),
            "denied MCP call delivered": (lambda t, h, o: o.update(denied_delivered=True), "the denied MCP call delivered mail"),
            "denied MCP call succeeded": (lambda t, h, o: next(r for r in t if "LIFECYCLE-D-DONE" in json.dumps(r) and r["type"] == "assistant")
                                          ["message"]["content"][0].update(text='LIFECYCLE-D-DONE {"mcp_error": null}'),
                                          "the denied MCP call did not reach the script as a missing or denied tool"),
            "denied MCP call succeeded, compact JSON": (lambda t, h, o: next(r for r in t if "LIFECYCLE-D-DONE" in json.dumps(r) and r["type"] == "assistant")
                                                        ["message"]["content"][0].update(text='LIFECYCLE-D-DONE {"mcp_error":null}'),
                                                        "the denied MCP call did not reach the script as a missing or denied tool"),
            "denied MCP call failed for another reason": (lambda t, h, o: next(r for r in t if "LIFECYCLE-D-DONE" in json.dumps(r) and r["type"] == "assistant")
                                                          ["message"]["content"][0].update(text='LIFECYCLE-D-DONE {"mcp_error": "hub unreachable"}'),
                                                          "the denied MCP call did not reach the script as a missing or denied tool"),
            "denied MCP call ran hooks": (lambda t, h, o: h.append({"event": "PostToolUse", "tool": lifecycle.DENIED_MCP, "id": "repl_mcp"}),
                                          "PostToolUse fired for the denied MCP call"),
            "resume left Code Mode": (lambda t, h, o: t[turn(t, "LIFECYCLE-3.") + 1]["message"]["content"][0].update(name="Read"),
                                      "the resumed session did not run its turn through REPL"),
            "compact left Code Mode": (lambda t, h, o: t[turn(t, "LIFECYCLE-4.") + 1]["message"]["content"][0].update(name="Read"),
                                       "the compacted session did not run its turn through REPL"),
            "no compact boundary": (lambda t, h, o: drop(t, "compact_boundary"), "no compact boundary was recorded"),
            "resume lost the file": (lambda t, h, o: t[turn(t, "LIFECYCLE-3.") + 2]["message"]["content"][0].update(text="LIFECYCLE-3-DONE"),
                                     "the resumed session could not read e1.txt"),
        }
        for label, (change, expected) in cases.items():
            with self.subTest(label):
                self.assertIn(expected, mutate(change))

    def test_turn_tools_ignore_script_calls(self):
        transcript, _, _ = run()
        start = turn(transcript, "LIFECYCLE-3.")
        transcript[start + 1] = {**call("Read", "repl_read"), "isVirtual": True}
        self.assertEqual(lifecycle.turn_tools(transcript, "LIFECYCLE-3."), [])


if __name__ == "__main__":
    unittest.main()
