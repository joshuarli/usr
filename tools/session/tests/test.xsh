##! Session inspector reader and handoff tests: shipped launcher, scratch homes, real SQLite files.

use view

error TestError = Failed(message: Str)

type Run = {code: Int, out: Str, err: Str}

const UNSET = ["-u", "CLAUDE_CONFIG_DIR", "-u", "CODEX_HOME", "-u", "PI_CODING_AGENT_SESSION_DIR", "-u", "PI_CODING_AGENT_DIR",
               "-u", "XDG_DATA_HOME", "-u", "ANTIGRAVITY_HOME", "-u", "DEVIN_SESSIONS_DIR"]

let source = Path(args[0])
let launcher = fp"{source}/dotfiles/base/.local/bin/session-inspect"
let fixtures = fp"{source}/tools/session/tests/fixtures"
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok()
}

proc fresh(name: Str) -> Result[Path, Error] {
  let home = fp"{temp}/{name}"
  home.mkdir(true)?
  Ok(home)
}

proc jsonl(file: Path, lines: List[Str]) -> Result[Unit, Error] {
  file.parent().mkdir(true)?
  file.write(lines.join(separator: "\n") + "\n")
}

proc tool(home: Path, words: List[Str], with_home: Bool = true) -> Result[Run, Error] {
  let home_words = if with_home { ["--home", home.display()] } else { [] }
  let ran = run.capture --text env @UNSET HOME=$home sh $launcher @words @home_words
  Ok(Run(code: ran.status.exit_code()?, out: ran.stdout, err: ran.stderr))
}

proc inspect(home: Path, agent: Str, identifier: Str) -> Result[Any, Error] {
  let ran = tool(home, ["inspect", agent, identifier, "--json"])?
  expect(ran.code == 0, f"inspect {agent} {identifier}: exit {ran.code}: {ran.err}")?
  json.decode(ran.out)
}

proc events_of(found: Any) -> List[Any] {
  view.elements(view.member(found, "events"))
}

proc kinds(found: Any) -> List[Str] {
  [view.text_member(item, "kind") ?? "" for item in events_of(found)]
}

proc claude(home: Path) -> Result[Path, Error] {
  let main = fp"{home}/.claude/projects/p/main1.jsonl"
  jsonl(main, [
    r"""{"type": "user", "sessionId": "main1", "cwd": "/repo", "timestamp": "t1", "message": {"role": "user", "content": "Fix it. token=ghp_abcdefghijklmnop"}}""",
    r"""{"type": "assistant", "sessionId": "main1", "cwd": "/repo", "timestamp": "t2", "message": {"role": "assistant", "content": [{"type": "text", "text": "Plan"}, {"type": "tool_use", "id": "call1", "name": "Bash", "input": {"command": "ls"}}]}}""",
    r"""{"type": "user", "sessionId": "main1", "cwd": "/repo", "timestamp": "t3", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "call1", "content": "ok", "is_error": false}]}}""",
    r"""{"type": "summary", "summary": "did work"}"""
  ])?
  jsonl(fp"{home}/.claude/projects/p/main1/subagents/agent-a1.jsonl", [
    r"""{"type": "user", "sessionId": "main1", "cwd": "/repo", "agentId": "a1", "isSidechain": true, "message": {"role": "user", "content": "child work"}}"""
  ])?
  Ok(main)
}

proc claude_records_ordered_events_and_lineage() -> Result[Unit, Error] {
  let home = fresh("claude")?
  let _ = claude(home)?
  let found = inspect(home, "claude", "main1")?
  expect(view.text_member(view.member(found, "session"), "workspace") == "/repo", "workspace")?
  expect(kinds(found) == ["message", "message", "tool_call", "tool_result", "summary"], "kinds " + kinds(found).join(separator: ","))?
  expect(view.text_member(events_of(found)[2], "tool") == "Bash", "tool name")?
  expect(view.text_member(view.member(found, "lineage"), "relation") == "root", "root lineage")?
  let child = inspect(home, "claude", "agent-a1")?
  let lineage = view.member(child, "lineage")
  expect(view.text_member(lineage, "parent_id") == "main1" and view.text_member(lineage, "relation") == "subagent" and
         view.text_member(lineage, "agent_id") == "a1", "subagent lineage")
}

proc json_layout_keeps_the_established_order_and_ascii() -> Result[Unit, Error] {
  let home = fresh("layout")?
  let _ = claude(home)?
  jsonl(fp"{home}/.claude/projects/p/uni1.jsonl", [
    r"""{"type": "user", "sessionId": "uni1", "timestamp": "t1", "message": {"role": "user", "content": "café 😀"}}"""
  ])?
  let ran = tool(home, ["inspect", "claude", "uni1", "--json"])?
  expect(ran.code == 0, ran.err)?
  expect(ran.out.starts_with("{\n  \"schema\": 1,\n  \"harness\": \"claude\",\n  \"session\": {\n    \"id\": \"uni1\",\n    \"workspace\": null,\n"),
         "top-level member order")?
  expect("\"text\": \"caf\\u00e9 \\ud83d\\ude00\"" in ran.out, "non-ASCII text is escaped")?
  let plain = tool(home, ["inspect", "claude", "main1"])?
  expect(plain.out == f"harness: claude\nsession: main1\nworkspace: /repo\ntranscript: {home.display()}/.claude/projects/p/main1.jsonl\nevents: 5\nlineage: root\nunknowns: parent session not recorded; token and cost usage not extracted\n",
         f"plain output {plain.out}")
}

proc code_mode_inner_calls_are_marked_as_script_calls() -> Result[Unit, Error] {
  let home = fresh("repl")?
  jsonl(fp"{home}/.claude/projects/p/repl1.jsonl", [
    r"""{"type": "assistant", "sessionId": "repl1", "cwd": "/repo", "timestamp": "t1", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "toolu_outer", "name": "REPL", "input": {"code": "await $`ls`"}}]}}""",
    r"""{"type": "assistant", "sessionId": "repl1", "cwd": "/repo", "timestamp": "t2", "isVirtual": true, "message": {"role": "assistant", "model": "<synthetic>", "content": [{"type": "tool_use", "id": "repl_inner", "name": "Bash", "input": {"command": "ls"}}]}}""",
    r"""{"type": "user", "sessionId": "repl1", "cwd": "/repo", "timestamp": "t3", "isVirtual": true, "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "repl_inner", "content": "", "is_error": false}]}}""",
    r"""{"type": "user", "sessionId": "repl1", "cwd": "/repo", "timestamp": "t4", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_outer", "content": "a b", "is_error": false}]}}"""
  ])?
  let found = inspect(home, "claude", "repl1")?
  let rows = [f"{view.text_member(item, "kind") ?? "-"}|{view.text_member(item, "tool") ?? "-"}|{view.text_member(item, "origin") ?? "-"}" for item in events_of(found)]
  expect(rows == ["tool_call|REPL|-", "tool_call|Bash|script", "tool_result|-|script", "tool_result|-|-"], "rows " + rows.join(separator: ","))?
  let draft = tool(home, ["handoff", "claude", "repl1"])?
  expect(draft.code == 0, draft.err)?
  expect("- `REPL`: " in draft.out, "outer call")?
  expect("- `Bash` (inside a script): " in draft.out, "inner call")?
  expect("- reported (inside a script)" in draft.out, "inner result")?
  expect("- reported: a b" in draft.out, "outer result")
}

proc real_code_mode_transcript_with_interrupted_and_completed_scripts() -> Result[Unit, Error] {
  let home = fresh("cm")?
  let main = fp"{home}/.claude/projects/p/cm1.jsonl"
  main.parent().mkdir(true)?
  let _ = fs.copy_file(fp"{fixtures}/claude-code-mode.jsonl", main)?
  let found = inspect(home, "claude", "cm1")?
  let events = events_of(found)
  var outer: List[Str] = []
  var script_calls: List[Str] = []
  for item in events {
    if view.text_member(item, "kind") != "tool_call" { continue }
    let tool_name = view.text_member(item, "tool") ?? ""
    if view.text_member(item, "origin") == null { outer = outer + [tool_name] } else { script_calls = script_calls + [tool_name] }
  }
  expect("REPL" in outer and "Poll" in outer and outer.len() == [name for name in outer if name == "REPL" or name == "Poll"].len(), "outer " + outer.join(separator: ","))?
  expect("Write" in script_calls and "Bash" in script_calls, "script " + script_calls.join(separator: ","))?
  var sleep = -1
  for index in range(events.len()) {
    if sleep < 0 and view.text_member(events[index], "origin") == "script" and "sleep 117" in (view.text_member(events[index], "text") ?? "") { sleep = index }
  }
  expect(sleep >= 0, "sleep call")?
  expect(view.text_member(events[sleep + 1], "status") == "error" and view.text_member(events[sleep + 1], "origin") == "script", "interrupted result")?
  expect("Still running when the code stopped" in (view.text_member(events[sleep + 1], "text") ?? ""), "interrupted text")?
  expect(![item for item in events if view.text_member(item, "text") == "[Request interrupted by user for tool use]"].is_empty(), "interrupt marker")?
  expect((view.text_member(events[events.len() - 1], "text") ?? "").starts_with("LIFECYCLE-3-DONE one"), "final message")?
  let draft = tool(home, ["handoff", "claude", "cm1"])?
  expect(draft.code == 0, draft.err)?
  expect("- `Bash` (inside a script): " in draft.out, "handoff call")?
  expect("- error (inside a script): Still running when the code stopped" in draft.out, "handoff result")
}

proc codex_records_tool_calls_and_extent() -> Result[Unit, Error] {
  let home = fresh("codex")?
  jsonl(fp"{home}/.codex/sessions/2026/01/01/rollout-2026-01-01-codex1.jsonl", [
    r"""{"type": "session_meta", "payload": {"id": "codex1", "session_id": "codex1", "cwd": "/repo", "parent_thread_id": null}}""",
    r"""{"type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "Fix"}]}}""",
    r"""{"type": "response_item", "payload": {"type": "function_call", "name": "exec", "call_id": "c1", "arguments": "{\"cmd\":\"ls\"}"}}""",
    r"""{"type": "response_item", "payload": {"type": "function_call_output", "call_id": "c1", "output": "ok"}}"""
  ])?
  let found = inspect(home, "codex", "codex1")?
  let session = view.member(found, "session")
  expect(view.text_member(session, "workspace") == "/repo", "workspace")?
  expect(view.integer(view.member(view.member(session, "extent"), "records")) == 4, "records")?
  expect(kinds(found) == ["message", "tool_call", "tool_result"], "kinds " + kinds(found).join(separator: ","))?
  expect(view.text_member(events_of(found)[1], "text") == "{\"cmd\": \"ls\"}", "tool input rendering")
}

proc pi_records_tool_parts() -> Result[Unit, Error] {
  let home = fresh("pi")?
  jsonl(fp"{home}/.pi/agent/sessions/p/2026-01-01_pi1.jsonl", [
    r"""{"type": "session", "id": "pi1", "cwd": "/repo", "parentSession": null}""",
    r"""{"type": "message", "timestamp": "t1", "message": {"role": "user", "content": [{"type": "text", "text": "Fix"}]}}""",
    r"""{"type": "message", "message": {"role": "assistant", "content": [{"type": "text", "text": "Plan"}, {"type": "toolCall", "id": "c1", "name": "bash", "arguments": {"command": "ls"}}, {"type": "toolResult", "toolCallId": "c1", "content": "ok"}]}}"""
  ])?
  let found = inspect(home, "pi", "pi1")?
  expect(kinds(found) == ["message", "message", "tool_call", "tool_result"], "kinds " + kinds(found).join(separator: ","))?
  expect(view.text_member(view.member(found, "session"), "workspace") == "/repo", "workspace")
}

proc database(file: Path, statements: List[Str]) -> Result[Unit, Error] {
  file.parent().mkdir(true)?
  with db = sqlite.open(file)? {
    for statement in statements {
      let _ = db.execute(statement)?
    }
  }
}

proc opencode_reads_sqlite_messages_and_parent() -> Result[Unit, Error] {
  let home = fresh("opencode")?
  database(fp"{home}/.local/share/opencode/opencode.db", [
    r"""create table session_v2(id text, directory text, parent_id text, time_updated integer)""",
    r"""create table session_message(id text, session_id text, type text, seq integer, data text)""",
    r"""create table session_part(message_id text, ordinal integer, type text, data text)""",
    r"""insert into session_v2 values('child', '/repo/.work/wt/a', 'main', 1)""",
    r"""insert into session_message values('m1', 'child', 'user', 1, '{"text": "Fix"}')""",
    r"""insert into session_message values('m2', 'child', 'assistant', 2, '{"time": {"created": "t1"}}')""",
    r"""insert into session_part values('m2', 0, 'text', '{"type": "text", "text": "Plan"}')""",
    r"""insert into session_part values('m2', 1, 'tool', '{"type": "tool", "name": "shell", "callID": "c1", "state": {"status": "completed", "input": {"command": "ls"}, "output": "ok"}}')"""
  ])?
  let found = inspect(home, "opencode", "child")?
  let lineage = view.member(found, "lineage")
  expect(view.text_member(view.member(found, "session"), "workspace") == "/repo/.work/wt/a", "workspace")?
  expect(view.text_member(lineage, "parent_id") == "main" and view.text_member(lineage, "relation") == "child" and view.member(lineage, "agent_id") == null,
         "lineage")?
  expect(kinds(found) == ["message", "message", "tool_call", "tool_result"], "kinds " + kinds(found).join(separator: ","))
}

proc devin_uses_transcript_and_database_metadata() -> Result[Unit, Error] {
  let home = fresh("devin")?
  let transcript = fp"{home}/.local/share/devin/cli/transcripts/devin1.json"
  transcript.parent().mkdir(true)?
  transcript.write(r"""{"session_id": "devin1", "steps": [
    {"source": "user", "message": "Fix", "timestamp": "t1"},
    {"source": "agent", "message": "Plan", "timestamp": "t2",
     "tool_calls": [{"function_name": "exec", "arguments": {"command": "ls"}, "tool_call_id": "c1"}],
     "observation": {"results": [{"source_call_id": "c1", "content": "ok"}]}}]}""")?
  database(fp"{home}/.local/share/devin/cli/sessions.db", [
    r"""create table sessions(id text, working_directory text, last_activity_at integer)""",
    r"""insert into sessions values('devin1', '/repo', 1)"""
  ])?
  let found = inspect(home, "devin", "devin1")?
  expect(view.text_member(view.member(found, "session"), "workspace") == "/repo", "workspace")?
  expect(kinds(found) == ["message", "message", "tool_call", "tool_result"], "kinds " + kinds(found).join(separator: ","))?
  expect(view.integer(view.member(view.member(view.member(found, "session"), "extent"), "steps")) == 2, "steps")
}

proc devin_database_follows_the_main_chain() -> Result[Unit, Error] {
  let home = fresh("devin-db")?
  database(fp"{home}/.local/share/devin/cli/sessions.db", [
    r"""create table sessions(id text, working_directory text, last_activity_at integer, main_chain_id integer)""",
    r"""create table message_nodes(session_id text, node_id integer, parent_node_id integer, chat_message text)""",
    r"""insert into sessions values('devin-db', '/repo', 1, 3)""",
    r"""insert into message_nodes values('devin-db', 1, null, '{"message_id": "m1", "role": "system", "content": "You are powered by SWE-2.1 Low."}')""",
    r"""insert into message_nodes values('devin-db', 2, 1, '{"message_id": "m2", "role": "user", "content": "Use the scout."}')""",
    r"""insert into message_nodes values('devin-db', 3, 2, '{"message_id": "m3", "role": "assistant", "content": "scout result", "tool_calls": [{"name": "run_subagent", "arguments": {"profile": "usr-scout"}}]}')""",
    r"""insert into message_nodes values('devin-db', 4, 2, '{"message_id": "branch", "role": "assistant", "content": "abandoned branch"}')"""
  ])?
  let found = inspect(home, "devin", "devin-db")?
  let extent = view.member(view.member(found, "session"), "extent")
  expect(view.integer(view.member(extent, "messages")) == 3 and view.integer(view.member(extent, "main_chain_id")) == 3, "extent")?
  expect([view.text_member(item, "text") ?? "" for item in events_of(found) if view.text_member(item, "text") == "abandoned branch"].is_empty(),
         "abandoned branch is skipped")?
  let events = events_of(found)
  expect(view.text_member(events[events.len() - 1], "tool") == "run_subagent", "last event is the subagent call")
}

proc antigravity_reads_transcript_and_subagent_registry() -> Result[Unit, Error] {
  let home = fresh("agy")?
  jsonl(fp"{home}/.gemini/antigravity-cli/brain/agy1/.system_generated/logs/transcript_full.jsonl", [
    r"""{"type": "USER_INPUT", "source": "USER_EXPLICIT", "content": "Fix", "created_at": "t1"}""",
    r"""{"type": "PLANNER_RESPONSE", "source": "MODEL", "content": "Plan", "tool_calls": [{"name": "run_command", "args": {"CommandLine": "ls"}}]}""",
    r"""{"type": "TOOL_RESPONSE", "content": "ok"}"""
  ])?
  let registry = fp"{home}/.gemini/antigravity-cli/brain/parent/.system_generated/subagents/agy1.json"
  registry.parent().mkdir(true)?
  registry.write(r"""{"conversationId": "agy1"}""")?
  let found = inspect(home, "antigravity", "agy1")?
  let lineage = view.member(found, "lineage")
  expect(view.text_member(lineage, "parent_id") == "parent" and view.text_member(lineage, "relation") == "subagent" and view.member(lineage, "agent_id") == null,
         "lineage")?
  expect(kinds(found) == ["message", "message", "tool_call", "tool_result"], "kinds " + kinds(found).join(separator: ","))?
  expect("workspace not recorded" in [view.string(item) ?? "" for item in view.elements(view.member(found, "unknowns"))], "unknowns")
}

proc trailing_blank_lines_do_not_hide_a_malformed_final_record() -> Result[Unit, Error] {
  let home = fresh("trailing")?
  let main = claude(home)?
  main.write(main.read_text()? + "{not json\n\n")?
  let found = inspect(home, "claude", "main1")?
  let extent = view.member(view.member(found, "session"), "extent")
  expect(view.integer(view.member(extent, "malformed_lines")) == 1, "malformed count")?
  expect(view.is_true(view.member(extent, "trailing_incomplete")), "trailing_incomplete")
}

proc missing_mismatched_and_invalid_ids_fail_explicitly() -> Result[Unit, Error] {
  let home = fresh("ids")?
  let _ = claude(home)?
  let missing = tool(home, ["inspect", "claude", "missing"])?
  expect(missing.code == 1 and "no claude session" in missing.err, f"missing: {missing.code} {missing.err}")?
  let invalid = tool(home, ["inspect", "claude", "../main1"])?
  expect(invalid.code == 2 and "invalid session ID" in invalid.err, f"invalid: {invalid.code} {invalid.err}")?
  let unknown = tool(home, ["inspect", "unknown", "main1"])?
  expect(unknown.code == 2 and "invalid choice" in unknown.err, f"unknown: {unknown.code} {unknown.err}")?
  jsonl(fp"{home}/.claude/projects/p/other.jsonl", [r"""{"type": "user", "sessionId": "elsewhere", "message": {"role": "user", "content": "x"}}"""])?
  let mismatch = tool(home, ["inspect", "claude", "other"])?
  expect(mismatch.code == 1 and "records elsewhere, not other" in mismatch.err, f"mismatch: {mismatch.code} {mismatch.err}")?
  jsonl(fp"{home}/.claude/projects/q/main1.jsonl", [r"""{"type": "user", "sessionId": "main1", "message": {"role": "user", "content": "x"}}"""])?
  let ambiguous = tool(home, ["inspect", "claude", "main1"])?
  expect(ambiguous.code == 1 and "matches 2 files" in ambiguous.err, f"ambiguous: {ambiguous.code} {ambiguous.err}")
}

proc malformed_database_fails_without_a_traceback() -> Result[Unit, Error] {
  let home = fresh("bad-db")?
  let database = fp"{home}/.local/share/opencode/opencode.db"
  database.parent().mkdir(true)?
  database.write("")?
  let ran = tool(home, ["inspect", "opencode", "missing"])?
  expect(ran.code == 1, f"exit {ran.code}")?
  expect("session-inspect:" in ran.err and !("Traceback" in ran.err) and !("traceback" in ran.err), ran.err)
}

proc handoff_redacts_and_writes_a_private_new_file() -> Result[Unit, Error] {
  let home = fresh("handoff")?
  let _ = claude(home)?
  let output = fp"{home}/private/handoff.md"
  let ran = tool(home, ["handoff", "claude", "main1", "--output", output.display()])?
  expect(ran.code == 0, ran.err)?
  expect(ran.out.trim() == output.display(), f"path {ran.out}")?
  let text = output.read_text()?
  expect("# Session handoff: claude main1" in text and "## Next action" in text, "sections")?
  expect(!("ghp_abcdefghijklmnop" in text) and "token[redacted]" in text, "redaction")?
  expect(fs.stat(output)?.mode.bit_and(511) == 384, "file mode 0600")?
  expect(fs.stat(output.parent())?.mode.bit_and(511) == 448, "directory mode 0700")?
  let again = tool(home, ["handoff", "claude", "main1", "--output", output.display()])?
  expect(again.code == 1 and "refusing to overwrite" in again.err, f"again: {again.code} {again.err}")?
  expect(output.read_text()? == text, "an existing draft is left untouched")
}

proc help_and_version_carry_the_owned_footer() -> Result[Unit, Error] {
  let home = fresh("help")?
  let bare = tool(home, [], false)?
  expect(bare.code == 0 and "usage: session-inspect" in bare.out, "bare help")?
  let long = tool(home, ["--help"], false)?
  expect(long.code == 0 and "Examples:" in long.out and "Maintained by Joshua Li: https://github.com/joshuarli/usr" in long.out, "--help")?
  expect(long.out == bare.out, "bare invocation prints the same text as --help")?
  let version = tool(home, ["--version"], false)?
  expect(version.code == 0 and "session-inspect 1" in version.out, "--version")?
  let usage = tool(home, ["inspect"], false)?
  expect(usage.code == 2 and "the following arguments are required: agent, session_id" in usage.err, f"usage: {usage.code} {usage.err}")
}

proc report(name: Str, outcome: Result[Unit, Error]) -> Bool {
  match outcome {
    Ok(_) => {
      print f"ok: {name}"
      true
    }
    Err(error) => {
      print f"FAIL: {name}: {error.message}"
      false
    }
  }
}

let results = [
  report("claude records ordered events and lineage", claude_records_ordered_events_and_lineage()),
  report("json layout keeps the established order and ascii", json_layout_keeps_the_established_order_and_ascii()),
  report("code mode inner calls are marked as script calls", code_mode_inner_calls_are_marked_as_script_calls()),
  report("real code mode transcript with interrupted and completed scripts", real_code_mode_transcript_with_interrupted_and_completed_scripts()),
  report("codex records tool calls and extent", codex_records_tool_calls_and_extent()),
  report("pi records tool parts", pi_records_tool_parts()),
  report("opencode reads sqlite messages and parent", opencode_reads_sqlite_messages_and_parent()),
  report("devin uses transcript and database metadata", devin_uses_transcript_and_database_metadata()),
  report("devin database follows the main chain", devin_database_follows_the_main_chain()),
  report("antigravity reads transcript and subagent registry", antigravity_reads_transcript_and_subagent_registry()),
  report("trailing blank lines do not hide a malformed final record", trailing_blank_lines_do_not_hide_a_malformed_final_record()),
  report("missing mismatched and invalid ids fail explicitly", missing_mismatched_and_invalid_ids_fail_explicitly()),
  report("malformed database fails without a traceback", malformed_database_fails_without_a_traceback()),
  report("handoff redacts and writes a private new file", handoff_redacts_and_writes_a_private_new_file()),
  report("help and version carry the owned footer", help_and_version_carry_the_owned_footer())
]
let failed = [passed for passed in results if !passed]
exit 1 unless failed.is_empty()
