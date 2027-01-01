##! Session inspector reader and handoff tests: shipped launcher, scratch homes, real SQLite files.

use view

error TestError = Failed(message: Str)

type Run = {code: Int, out: Str, err: Str}

const UNSET = ["-u", "CLAUDE_CONFIG_DIR", "-u", "CODEX_HOME", "-u", "PI_CODING_AGENT_SESSION_DIR", "-u", "PI_CODING_AGENT_DIR",
               "-u", "XDG_DATA_HOME", "-u", "ANTIGRAVITY_HOME", "-u", "DEVIN_SESSIONS_DIR", "-u", "FX_HOME",
               "-u", "XFX_STATE_HOME", "-u", "XD_STATE_HOME", "-u", "XDG_STATE_HOME", "-u", "XFX_XD_DIR"]

let source = Path(args[0])
let launcher = fp"{source}/dotfiles/base/.local/bin/session-inspect"
let fixtures = fp"{source}/tools/session/tests/fixtures"
let golden = fp"{source}/tools/session/fixtures"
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

proc tool(home: Path, words: List[Str], with_home: Bool = true, overlay: Map[Str] = {}) -> Result[Run, Error] {
  let home_words = if with_home { ["--home", home.display()] } else { [] }
  let extra = [f"{key}={value}" for {key, value} in overlay]
  # The one test of the budget sets this too; the others must not wait for the host's free memory.
  let ran = run.capture --text env @UNSET HOME=$home USR_ADMISSION=off @extra sh $launcher @words @home_words
  Ok(Run(code: ran.status.exit_code()?, out: ran.stdout, err: ran.stderr))
}

proc write_script(location: Path, text: Str) -> Result[Unit, Error] {
  location.parent().mkdir(true)?
  location.write(text, mode: 0o755)?
  Ok()
}

proc fixture_bin(home: Path, name: Str, text: Str, source_dir: Path) -> Result[Map[Str], Error] {
  let bin = fp"{home}/fake-bin"
  write_script(fp"{bin}/{name}", text.replace("@SOURCE@", with: source_dir.display()))?
  Ok({PATH: f"{bin.display()}:{env.get_or("PATH", "")?}"})
}

const XFX_SCRIPT = """#!/bin/sh
id=""
xd=""
while [ $# -gt 0 ]; do
  case "$1" in
    --session) shift; id="$1" ;;
    --xd-store) shift; xd="$1" ;;
  esac
  shift
done
file="@SOURCE@/$id.json"
if [ ! -f "$file" ]; then
  printf 'session not found: %s\\n' "$id" >&2
  exit 1
fi
cat "$file"
"""

const XD_SCRIPT = """#!/bin/sh
if [ "$1" != "observe" ]; then
  printf 'unsupported fake xd command\\n' >&2
  exit 2
fi
cat "@SOURCE@/observe.jsonl"
"""

proc fake_stores(home: Path) -> Result[Map[Str], Error] {
  let source_dir = fp"{home}/observation-fixtures"
  source_dir.mkdir(true)?
  let env_words = fixture_bin(home, "xfx", XFX_SCRIPT, source_dir)?
  let _ = fixture_bin(home, "xd.xsh", XD_SCRIPT, source_dir)?
  Ok(env_words)
}

proc load_fixture(name: Str) -> Result[Str, Error] {
  fp"{golden}/observe-v1/{name}.json".read_text()
}

proc install_fixture(home: Path, session_id: Str, name: Str) -> Result[Unit, Error] {
  let text = load_fixture(name)?
  fp"{home}/observation-fixtures/{session_id}.json".write(text)?
  Ok()
}

proc install_document(home: Path, session_id: Str, document: Str) -> Result[Unit, Error] {
  fp"{home}/observation-fixtures/{session_id}.json".write(document)?
  Ok()
}

proc state_session(home: Path, session_id: Str) -> Result[Unit, Error] {
  fp"{home}/.local/state/xfx/sessions/v2/{session_id}".mkdir(true)?
  Ok()
}

proc document_with_id(text: Str, old_id: Str, new_id: Str) -> Str {
  text.replace(old_id, with: new_id)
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

proc scan_filters_records_in_the_window() -> Result[Unit, Error] {
  let home = fresh("scan")?
  jsonl(fp"{home}/.claude/projects/p/one.jsonl", [
    r"""{"timestamp": "2026-12-20T16:54:57.999Z", "type": "early", "tag": "hit"}""",
    r"""{"timestamp": "2026-12-20T16:54:58.123Z", "type": "first", "tag": "hit", "n": {"a": 1}}""",
    r"""{"timestamp": "2026-12-20T17:00:00Z", "type": "other", "tag": "miss"}""",
    r"""{"timestamp": "2026-12-20T17:00:0""",
    r"""{"timestamp": "2026-12-20T18:00:00Z", "type": "end", "tag": "hit"}"""
  ])?
  jsonl(fp"{home}/.claude/projects/p/one/subagents/two.jsonl", [r"""{"timestamp": "2026-12-20T17:30:00Z", "type": "child", "tag": "hit"}"""])?
  let window = ["--since", "2026-12-20T16:54:58Z", "--until", "2026-12-20T18:00:00Z"]
  let all = tool(home, ["scan", "claude", @window, ".type"])?
  expect(all.code == 0 and all.out == "first\nother\nchild\n", f"window: {all.code} {all.out} {all.err}")?
  expect("read 2 transcripts" in all.err, "count: " + all.err)?
  let matched = tool(home, ["scan", "claude", @window, "--match", "\"hit\"", "--match", "absent", ".n // empty"])?
  expect(matched.out == "{\"a\":1}\n", "match: " + matched.out + matched.err)?
  for refused in [["scan", "claude", ".type"], ["scan", "claude", "--since", "yesterday", ".type"], ["scan", "opencode", @window, ".type"],
                  ["scan", "claude", @window, "[inputs]"], ["scan", "claude", @window]] {
    let ran = tool(home, refused)?
    expect(ran.code == 2 and ran.out == "", refused.join(separator: " ") + f": {ran.code} {ran.out}")?
  }
  let attached = tool(home, ["scan", f"--home={home.display()}", "--since=2026-12-20T16:54:58Z", "--match=first", "--", "claude", ".type"], with_home: false)?
  expect(attached.out == "first\n", "attached values and --: " + attached.out + attached.err)?
  expect(tool(home, ["scan", "claude", @window, ".message.input"])?.code == 0, "a field named input is allowed")?
  expect(tool(home, ["scan", "claude", @window, ".type | nonsense("])?.code == 1, "a bad filter fails")?
  expect(tool(home, ["scan", "codex", @window, ".type"])?.code == 1, "a missing store is not an empty one")
}

const CALL = r"""{"type": "assistant", "timestamp": "2026-12-20T17:00:0@SECOND@Z", "sessionId": "session1", "cwd": "/work/tree", "agentId": @AGENT@, "message": {"id": "@ID@", "model": "@MODEL@", "usage": {@USAGE@}, "content": [@CONTENT@]}}"""

proc call(id: Str, second: Int, usage: Str, content: Str, model: Str = "large", agent: Str = "null") -> Str {
  CALL.replace("@ID@", with: id).replace("@SECOND@", with: f"{second}").replace("@USAGE@", with: usage).replace("@CONTENT@", with: content)
    .replace("@MODEL@", with: model).replace("@AGENT@", with: agent)
}

proc cost_counts_each_call_once_and_weights_it() -> Result[Unit, Error] {
  let home = fresh("cost")?
  let words = r"""{"type": "text", "text": "hi"}"""
  let poll = r"""{"type": "tool_use", "name": "Poll"}"""
  let shell = r"""{"type": "tool_use", "name": "Bash"}"""
  let first = r""""input_tokens": 100, "cache_creation_input_tokens": 1000, "cache_creation": {"ephemeral_1h_input_tokens": 600}, "output_tokens": """
  let early = call("m0", 0, first + "9", words).replace("17:00:00", with: "16:00:00")
  let main = [
    early,
    call("m1", 1, first + "1", words),
    call("m1", 1, first + "10", shell),
    call("m2", 2, r""""cache_read_input_tokens": 1000, "output_tokens": 0""", poll),
    call("m3", 3, r""""cache_creation_input_tokens": 40001, "cache_read_input_tokens": 160000, "output_tokens": 0""", poll + ", " + shell),
    call("m4", 4, r""""input_tokens": 5""", words, model: "<synthetic>")
  ]
  jsonl(fp"{home}/.claude/projects/p/session1.jsonl", main)?
  jsonl(fp"{home}/.claude/projects/p/session1-fork.jsonl", main)?
  let child = fp"{home}/.claude/projects/p/session1/subagents/agent-a1.jsonl"
  jsonl(child, [call("s1", 5, r""""input_tokens": 50000""", poll + ", " + words, agent: "\"a1\""),
                call("s2", 6, r""""output_tokens": 7""", words, model: "small", agent: "\"a1\"")])?
  fp"{child.parent()}/agent-a1.meta.json".write(r"""{"description": "Port the parser"}""")?
  let window = ["cost", "claude", "--since", "2026-12-20T16:54:58Z", "--until", "2026-12-20T18:00:00Z"]

  let exact = tool(home, [@window, "--json"])?
  expect(exact.code == 0, exact.err)?
  let models = view.elements(view.member(json.decode(exact.out)?, "models"))
  expect([view.text_member(item, "model") ?? "" for item in models] == ["large", "small"], "models apart, largest first: " + exact.out)?
  let agents = view.elements(view.member(models[0], "agents"))
  expect(agents.len() == 2, "a fork repeats no call: " + exact.out)?
  let totals = view.member(agents[0], "totals")
  let counts = [view.integer(view.member(totals, name)) ?? -1
                for name in ["calls", "input", "write", "read", "output", "over_200k", "wait_only", "rewrites", "context"]]
  expect(counts == [3, 100, 41001, 161000, 10, 1, 1, 1, 67367], "main counts " + exact.out)?
  match view.member(totals, "units").require(Float) {
    Ok(units) => expect(units > 67951.24 and units < 67951.26, f"units {units}")?
    Err(_) => expect(false, "units is a number")?
  }

  let shown = tool(home, window)?
  expect("session1 tree" in shown.out and "session1   agent Port the parser" in shown.out and "58%" in shown.out, shown.out)?
  let empty = tool(home, ["cost", "claude", "--since", "2027-01-01T00:00:00Z"])?
  expect(empty.code == 0 and empty.out == "no model calls in this window\n", "empty window: " + empty.out + empty.err)?
  for refused in [["cost", "claude"], ["cost", "opencode", "--since", "2026-12-20T16:54:58Z"], ["cost", "claude", "--since", "yesterday"],
                  ["cost", "claude", "--since", "2026-12-20T16:54:58Z", "--match", "x"],
                  [@window, "--since", "2026-12-20T16:54:58Z"], [@window, "--json", "--json"]] {
    expect(tool(home, refused)?.code == 2, refused.join(separator: " "))?
  }
  Ok()
}

proc only_a_store_wide_read_enters_the_host_budget() -> Result[Unit, Error] {
  let home = fresh("budget")?
  let _ = claude(home)?
  for {words, budgeted} in [{words: ["scan", "claude", "--since", "2026-12-20T16:54:58Z", ".type"], budgeted: true}, {words: ["scan", "--help"], budgeted: false},
                            {words: ["cost", "claude", "--since", "2026-12-20T16:54:58Z"], budgeted: true}, {words: ["cost", "--help"], budgeted: false},
                            {words: ["inspect", "claude", "main1"], budgeted: false}] {
    let ran = run.capture --text env @UNSET HOME=$home USR_ADMISSION=off sh $launcher @words
    let entered = "runs outside the host budget" in ran.stderr
    expect(ran.status.exit_code()? == 0 and entered == budgeted, words.join(separator: " ") + ": " + ran.stderr)?
  }
  Ok()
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

# The lines as Codex writes them: the time, and the type of a compaction, stand beside the payload.
proc codex_keeps_times_and_compactions() -> Result[Unit, Error] {
  let home = fresh("codex-lines")?
  jsonl(fp"{home}/.codex/sessions/2026/01/01/rollout-2026-01-01-codex2.jsonl", [
    r"""{"timestamp": "2026-01-01T00:00:00.000Z", "type": "session_meta", "payload": {"id": "codex2", "cwd": "/repo"}}""",
    r"""{"timestamp": "2026-01-01T00:00:01.000Z", "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "Fix"}]}}""",
    r"""{"timestamp": "2026-01-01T00:00:02.000Z", "type": "compacted", "payload": {"message": "Fixed so far"}}"""
  ])?
  let found = inspect(home, "codex", "codex2")?
  expect(kinds(found) == ["message", "summary"], "kinds " + kinds(found).join(separator: ","))?
  expect(view.text_member(events_of(found)[0], "timestamp") == "2026-01-01T00:00:01.000Z", "message time")?
  expect(view.text_member(events_of(found)[1], "text") == "Fixed so far", "compaction text")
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

proc fx_records_committed_turns_and_full_blob_results() -> Result[Unit, Error] {
  let home = fresh("fx")?
  let directory = fp"{home}/.fx/sessions/v2/fxmain"
  let blob = fp"{directory}/blobs/abcdef0123456789"
  jsonl(fp"{directory}/log.jsonl", [
    r"""{"v":1,"seq":1,"ts":1797536115571,"kind":"session_created","id":"fxmain","workspace":"/repo","role":"root","host":"app"}""",
    r"""{"v":1,"seq":2,"ts":1797536115571,"kind":"turn_started","turn":1}""",
    r"""{"v":1,"seq":3,"ts":1797536115571,"kind":"item","turn":1,"type":"user","data":{"text":"Fix"}}""",
    r"""{"v":1,"seq":4,"ts":1797536115572,"kind":"item","turn":1,"type":"assistant_running","data":{"text":"Plan"}}""",
    r"""{"v":1,"seq":5,"ts":1797536115573,"kind":"item","turn":1,"type":"assistant","data":{"text":"Plan"}}""",
    r"""{"v":1,"seq":6,"ts":1797536115574,"kind":"item","turn":1,"type":"tool_call","data":{"call_id":"c1","tool_name":"shell","arguments_json":"{\"command\":\"ls\"}"}}""",
    r"""{"v":1,"seq":7,"ts":1797536115575,"kind":"item","turn":1,"type":"tool_result","data":{"call_id":"c1","tool_name":"shell","status":"success","artifact_ref":"result-abcdef0123456789.txt","preview":"[preview]"}}""",
    r"""{"v":1,"seq":8,"ts":1797536115576,"kind":"turn_committed","turn":1}""",
    r"""{"v":1,"seq":9,"ts":1797536115577,"kind":"turn_started","turn":2}""",
    r"""{"v":1,"seq":10,"ts":1797536115578,"kind":"item","turn":2,"type":"user","data":{"text":"uncommitted"}}""",
    r"""{"v":1,"seq":11,"ts":1797536115579,"kind":"item","turn":2,"type":"assistant","data":{"text":"later"}}"""
  ])?
  blob.parent().mkdir(true)?
  blob.write("full result text")?
  let found = inspect(home, "fx", "fxmain")?
  let session = view.member(found, "session")
  let extent = view.member(session, "extent")
  let lineage = view.member(found, "lineage")
  expect(view.text_member(session, "workspace") == "/repo", "workspace")?
  expect(view.integer(view.member(extent, "committed_turns")) == 1, "committed turns")?
  expect(kinds(found) == ["message", "message", "tool_call", "tool_result"], "kinds " + kinds(found).join(separator: ","))?
  expect(view.text_member(lineage, "relation") == "root" and view.member(lineage, "parent_id") == null, "lineage")?
  let events = events_of(found)
  expect(view.text_member(events[0], "timestamp") == "2026-12-17T19:35:15Z", "timestamp")?
  expect(view.text_member(events[2], "tool") == "shell" and view.text_member(events[2], "text") == "{\"command\": \"ls\"}", "tool call")?
  expect(view.text_member(events[3], "text") == "full result text" and view.text_member(events[3], "status") == "reported", "blob result")?
  expect(view.text_member(events[3], "call_id") == "c1", "result call id")?
  expect([view.text_member(item, "text") ?? "" for item in events if view.text_member(item, "text") == "later" or view.text_member(item, "text") == "uncommitted"].is_empty(), "uncommitted turn skipped")?
  let draft = tool(home, ["handoff", "fx", "fxmain"])?
  expect(draft.code == 0 and "# Session handoff: fx fxmain" in draft.out and "full result text" in draft.out, f"handoff: {draft.code} {draft.err}")?
  jsonl(fp"{home}/.fx/sessions/v2/fxopen/log.jsonl", [
    r"""{"v":1,"seq":1,"ts":1797536115571,"kind":"session_created","id":"fxopen","workspace":"/repo","role":"root"}""",
    r"""{"v":1,"seq":2,"ts":1797536115572,"kind":"item","turn":1,"type":"user","data":{"text":"open"}}"""
  ])?
  let open = inspect(home, "fx", "fxopen")?
  expect(events_of(open).is_empty(), "no committed events")?
  expect("no committed turn recorded" in [view.string(item) ?? "" for item in view.elements(view.member(open, "unknowns"))], "open unknown")
}

proc fx_child_lineage_and_latest() -> Result[Unit, Error] {
  let home = fresh("fx-lineage")?
  let repo = fresh("fx-repo")?
  let dir = repo.display()
  let old = fp"{home}/.fx/sessions/v2/fxold"
  let fresh = fp"{home}/.fx/sessions/v2/fxnew"
  let child = fp"{home}/.fx/sessions/v2/fxchild"
  jsonl(fp"{old}/log.jsonl", [
    f"""{{"v":1,"seq":1,"ts":1700000000000,"kind":"session_created","id":"fxold","workspace":"{dir}","role":"root"}}""",
    r"""{"v":1,"seq":2,"ts":1700000000000,"kind":"item","turn":1,"type":"user","data":{"text":"old"}}""",
    r"""{"v":1,"seq":3,"ts":1700000000000,"kind":"turn_committed","turn":1}"""
  ])?
  jsonl(fp"{fresh}/log.jsonl", [
    f"""{{"v":1,"seq":1,"ts":1700000001000,"kind":"session_created","id":"fxnew","workspace":"{dir}","role":"root"}}""",
    r"""{"v":1,"seq":2,"ts":1700000001000,"kind":"item","turn":1,"type":"user","data":{"text":"new"}}""",
    r"""{"v":1,"seq":3,"ts":1700000001000,"kind":"turn_committed","turn":1}"""
  ])?
  jsonl(fp"{child}/log.jsonl", [
    f"""{{"v":1,"seq":1,"ts":1700000002000,"kind":"session_created","id":"fxchild","workspace":"{dir}","role":"child","host":"child","parent":"fxnew"}}""",
    r"""{"v":1,"seq":2,"ts":1700000002000,"kind":"item","turn":1,"type":"user","data":{"text":"child"}}""",
    r"""{"v":1,"seq":3,"ts":1700000002000,"kind":"turn_committed","turn":1}"""
  ])?
  let lineage = view.member(inspect(home, "fx", "fxchild")?, "lineage")
  expect(view.text_member(lineage, "parent_id") == "fxnew" and view.text_member(lineage, "relation") == "subagent", "child lineage")?
  let found = tool(home, ["inspect", "fx", "latest", "--dir", dir, "--json"])?
  expect(found.code == 0, f"latest: {found.code} {found.err}")?
  expect(view.text_member(view.member(json.decode(found.out)?, "session"), "id") == "fxnew", "latest id")?
  let missing = tool(home, ["inspect", "fx", "missing"])?
  expect(missing.code == 1 and "no fx session" in missing.err, f"missing: {missing.code} {missing.err}")?
  jsonl(fp"{home}/.fx/sessions/v2/other/log.jsonl", [
    r"""{"v":1,"seq":1,"ts":1700000003000,"kind":"session_created","id":"elsewhere","workspace":"/repo","role":"root"}"""
  ])?
  let mismatch = tool(home, ["inspect", "fx", "other"])?
  expect(mismatch.code == 1 and "records elsewhere, not other" in mismatch.err, f"mismatch: {mismatch.code} {mismatch.err}")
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


proc latest_resolves_by_recorded_workspace_and_timestamps() -> Result[Unit, Error] {
  let home = fresh("latest-claude")?
  let repo = fresh("latest-repo")?
  let other = fresh("latest-other")?
  let dir = repo.display()
  let elsewhere = other.display()
  jsonl(fp"{home}/.claude/projects/p/old.jsonl", [
    f"""{{"type": "user", "sessionId": "old", "cwd": "{dir}", "timestamp": "2026-01-01T00:00:00Z", "message": {{"role": "user", "content": "old"}}}}"""
  ])?
  jsonl(fp"{home}/.claude/projects/p/fresh.jsonl", [
    f"""{{"type": "user", "sessionId": "fresh", "cwd": "{dir}", "timestamp": "2026-02-01T00:00:00Z", "message": {{"role": "user", "content": "new"}}}}"""
  ])?
  jsonl(fp"{home}/.claude/projects/p/newer-elsewhere.jsonl", [
    f"""{{"type": "user", "sessionId": "newer-elsewhere", "cwd": "{elsewhere}", "timestamp": "2026-03-01T00:00:00Z", "message": {{"role": "user", "content": "other"}}}}"""
  ])?
  jsonl(fp"{home}/.claude/projects/p/fresh/subagents/child.jsonl", [
    f"""{{"type": "user", "sessionId": "fresh", "cwd": "{dir}", "agentId": "child", "isSidechain": true, "timestamp": "2026-04-01T00:00:00Z", "message": {{"role": "user", "content": "child"}}}}"""
  ])?
  let found = tool(home, ["inspect", "claude", "latest", "--dir", dir, "--json"])?
  expect(found.code == 0, f"latest: {found.code} {found.err}")?
  expect(view.text_member(view.member(json.decode(found.out)?, "session"), "id") == "fresh", "latest id")?
  let in_dir = cd (repo) { run.capture --text env @UNSET HOME=$home sh $launcher inspect claude latest --json }?
  expect(in_dir.status.exit_code()? == 0 and view.text_member(view.member(json.decode(in_dir.stdout)?, "session"), "id") == "fresh",
         f"cwd default: {in_dir.stderr} {in_dir.stdout}")?
  let draft = tool(home, ["handoff", "claude", "latest", "--dir", dir])?
  expect(draft.code == 0 and "# Session handoff: claude fresh" in draft.out, f"handoff latest: {draft.code} {draft.err}")?
  let missing = tool(home, ["inspect", "claude", "latest", "--dir", fp"{home}/empty".display(), "--json"])?
  expect(missing.code == 1 and "no claude session records workspace" in missing.err, f"missing workspace: {missing.code} {missing.err}")?
  let wrong = tool(home, ["inspect", "claude", "fresh", "--dir", dir])?
  expect(wrong.code == 2 and "--dir is only valid with latest" in wrong.err, f"dir without latest: {wrong.code} {wrong.err}")?
  let unrecorded = tool(home, ["inspect", "antigravity", "latest", "--dir", dir])?
  expect(unrecorded.code == 1 and "do not record a workspace" in unrecorded.err, f"antigravity: {unrecorded.code} {unrecorded.err}")
}

proc latest_reads_past_records_without_a_directory_and_long_lines() -> Result[Unit, Error] {
  let repo = fresh("latest-late-repo")?
  let dir = repo.display()
  let long = "é".repeat(100000)?
  let paste = f"""{{"type": "user", "sessionId": "new", "cwd": "{dir}", "timestamp": "2026-02-01T00:00:00Z", "message": {{"role": "user", "content": "{long}"}}}}"""
  let older = f"""{{"type": "user", "sessionId": "old", "cwd": "{dir}", "timestamp": "2026-01-01T00:00:00Z", "message": {{"role": "user", "content": "old"}}}}"""
  let snapshot = """{"type": "file-history-snapshot", "messageId": "m", "snapshot": {}}"""
  let answer = f"""{{"type": "assistant", "sessionId": "new", "cwd": "{dir}", "timestamp": "2026-02-01T00:00:01Z", "message": {{"role": "assistant", "content": [{{"type": "text", "text": "a"}}]}}}}"""
  let cases: List[List[Str]] = [[snapshot, answer], [paste, answer], [snapshot, paste], [snapshot, answer, paste]]
  for index in range(cases.len()) {
    let home = fresh(f"latest-late-{index}")?
    jsonl(fp"{home}/.claude/projects/p/old.jsonl", [older])?
    jsonl(fp"{home}/.claude/projects/p/new.jsonl", cases[index])?
    let found = tool(home, ["inspect", "claude", "latest", "--dir", dir, "--json"])?
    expect(found.code == 0, f"case {index}: {found.code} {found.err}")?
    expect(view.text_member(view.member(json.decode(found.out)?, "session"), "id") == "new", f"case {index}: latest id")?
  }
  let codex = fresh("latest-long-meta")?
  jsonl(fp"{codex}/.codex/sessions/2026/02/01/rollout-long.jsonl", [
    f"""{{"timestamp": "2026-02-01T00:00:00Z", "type": "session_meta", "payload": {{"id": "long", "timestamp": "2026-02-01T00:00:00Z", "cwd": "{dir}", "base_instructions": {{"text": "{long}"}}}}}}"""
  ])?
  for name in ["latest", "long"] {
    let found = tool(codex, ["inspect", "codex", name, "--json"] + (if name == "latest" { ["--dir", dir] } else { [] }))?
    expect(found.code == 0, f"codex {name}: {found.code} {found.err}")?
  }
  # The tail that is read first starts inside a character for one of these two lengths.
  for pad in ["", "x"] {
    let home = fresh(f"latest-cut{pad}")?
    jsonl(fp"{home}/.claude/projects/p/old.jsonl", [older])?
    jsonl(fp"{home}/.claude/projects/p/new.jsonl", [paste, answer.replace("\"a\"", with: f"\"a{pad}\"")])?
    let found = tool(home, ["inspect", "claude", "latest", "--dir", dir, "--json"])?
    expect(found.code == 0, f"cut character{pad}: {found.code} {found.err}")?
  }
  Ok()
}

pure claude_user(flags: Str, content: Str) -> Str {
  f"""{{"type": "user", "sessionId": "meta", "cwd": "/tmp", {flags}"message": {{"role": "user", "content": {content}}}}}"""
}

proc handoff_goal_leaves_out_what_claude_wrote_itself() -> Result[Unit, Error] {
  let home = fresh("handoff-meta")?
  jsonl(fp"{home}/.claude/projects/p/meta.jsonl", [
    claude_user("", "\"fix the menu\""),
    claude_user("\"isCompactSummary\": true, ", "\"This session is being continued\""),
    claude_user("\"isMeta\": true, ", "\"Stop hook feedback\""),
    claude_user("\"isMeta\": true, ", "[{\"type\": \"text\", \"text\": \"Base directory for this skill\"}]"),
    claude_user("\"isMeta\": true, ", "\"Continue from where you left off.\"")
  ])?
  let draft = tool(home, ["handoff", "claude", "meta"])?
  expect(draft.code == 0 and "## Goal and authority\n\n- fix the menu\n\n## Workspace" in draft.out, f"goal: {draft.code} {draft.err} {draft.out}")?
  let shown = tool(home, ["inspect", "claude", "meta", "--json"])?
  let kinds = [f"{view.text_member(event, "role") ?? ""} {view.text_member(event, "kind") ?? ""}" for event in view.elements(view.member(json.decode(shown.out)?, "events"))]
  expect(kinds == ["user message", "system summary", "system system", "system system", "system system"], kinds.join(separator: ", "))
}

proc latest_fails_on_tied_activity_and_uses_mtime_when_no_timestamps() -> Result[Unit, Error] {
  let home = fresh("latest-tie")?
  let repo = fresh("latest-tie-repo")?
  let dir = repo.display()
  jsonl(fp"{home}/.claude/projects/p/one.jsonl", [
    f"""{{"type": "user", "sessionId": "one", "cwd": "{dir}", "timestamp": "2026-01-01T00:00:00Z", "message": {{"role": "user", "content": "one"}}}}"""
  ])?
  jsonl(fp"{home}/.claude/projects/p/two.jsonl", [
    f"""{{"type": "user", "sessionId": "two", "cwd": "{dir}", "timestamp": "2026-01-01T00:00:00Z", "message": {{"role": "user", "content": "two"}}}}"""
  ])?
  let tied = tool(home, ["inspect", "claude", "latest", "--dir", dir])?
  expect(tied.code == 1 and "ambiguous: one, two" in tied.err, f"tie: {tied.code} {tied.err}")?
  let mixed = fresh("latest-mixed")?
  jsonl(fp"{mixed}/.claude/projects/p/stamped.jsonl", [
    f"""{{"type": "user", "sessionId": "stamped", "cwd": "{dir}", "timestamp": "2026-01-01T00:00:00Z", "message": {{"role": "user", "content": "one"}}}}"""
  ])?
  jsonl(fp"{mixed}/.claude/projects/p/plain.jsonl", [
    f"""{{"type": "user", "sessionId": "plain", "cwd": "{dir}", "message": {{"role": "user", "content": "two"}}}}"""
  ])?
  let mixed_run = tool(mixed, ["inspect", "claude", "latest", "--dir", dir])?
  expect(mixed_run.code == 1 and "some lack event timestamps" in mixed_run.err, f"mixed: {mixed_run.code} {mixed_run.err}")?
  let broken = fresh("latest-broken")?
  jsonl(fp"{broken}/.claude/projects/p/bad.jsonl", [
    f"""{{"type": "user", "sessionId": "bad", "cwd": "{dir}", "timestamp": "not-a-date", "message": {{"role": "user", "content": "bad"}}}}"""
  ])?
  let invalid = tool(broken, ["inspect", "claude", "latest", "--dir", dir])?
  expect(invalid.code == 1 and "invalid event timestamp: not-a-date" in invalid.err, f"invalid stamp: {invalid.code} {invalid.err}")?
  let fallback = fresh("latest-mtime")?
  let old = fp"{fallback}/.claude/projects/p/older.jsonl"
  let fresh_file = fp"{fallback}/.claude/projects/p/mtime.jsonl"
  jsonl(old, [f"""{{"type": "user", "sessionId": "older", "cwd": "{dir}", "message": {{"role": "user", "content": "old"}}}}"""])?
  jsonl(fresh_file, [f"""{{"type": "user", "sessionId": "mtime", "cwd": "{dir}", "message": {{"role": "user", "content": "new"}}}}"""])?
  fs.set_times(old, atime_ns: 1000000000, mtime_ns: 1000000000)?
  fs.set_times(fresh_file, atime_ns: 2000000000, mtime_ns: 2000000000)?
  let found = tool(fallback, ["inspect", "claude", "latest", "--dir", dir, "--json"])?
  expect(found.code == 0, f"mtime latest: {found.code} {found.err}")?
  expect(view.text_member(view.member(json.decode(found.out)?, "session"), "id") == "mtime", "mtime latest id")
}

proc latest_resolves_opencode_and_excludes_child_sessions() -> Result[Unit, Error] {
  let home = fresh("latest-opencode")?
  let repo = fresh("latest-opencode-repo")?
  let other = fresh("latest-opencode-other")?
  let dir = repo.display()
  let elsewhere = other.display()
  database(fp"{home}/.local/share/opencode/opencode.db", [
    r"""create table session_v2(id text, directory text, parent_id text, time_updated integer)""",
    r"""create table session_message(id text, session_id text, type text, seq integer, data text)""",
    r"""create table session_part(message_id text, ordinal integer, type text, data text)""",
    f"""insert into session_v2 values('main', '{dir}', null, 100)""",
    f"""insert into session_v2 values('child', '{dir}', 'main', 300)""",
    f"""insert into session_v2 values('elsewhere', '{elsewhere}', null, 400)""",
    r"""insert into session_message values('m1', 'main', 'user', 1, '{"text": "Fix"}')"""
  ])?
  let found = tool(home, ["inspect", "opencode", "latest", "--dir", dir, "--json"])?
  expect(found.code == 0, f"opencode latest: {found.code} {found.err}")?
  expect(view.text_member(view.member(json.decode(found.out)?, "session"), "id") == "main", "opencode latest id")
}


proc latest_resolves_codex_pi_and_devin() -> Result[Unit, Error] {
  let home = fresh("latest-more")?
  let repo = fresh("latest-more-repo")?
  let dir = repo.display()
  jsonl(fp"{home}/.codex/sessions/2026/01/01/rollout-old.jsonl", [
    f"""{{"type": "session_meta", "payload": {{"id": "codex-old", "session_id": "codex-old", "cwd": "{dir}", "parent_thread_id": null}}}}""",
    r"""{"type": "response_item", "payload": {"type": "message", "role": "user", "content": "old", "timestamp": "2026-01-01T00:00:00Z"}}"""
  ])?
  jsonl(fp"{home}/.codex/sessions/2026/01/01/rollout-new.jsonl", [
    f"""{{"type": "session_meta", "payload": {{"id": "codex-new", "session_id": "codex-new", "cwd": "{dir}", "parent_thread_id": null}}}}""",
    r"""{"type": "response_item", "payload": {"type": "message", "role": "user", "content": "new", "timestamp": "2026-02-01T00:00:00Z"}}"""
  ])?
  jsonl(fp"{home}/.codex/sessions/2026/01/01/rollout-child.jsonl", [
    f"""{{"type": "session_meta", "payload": {{"id": "codex-child", "session_id": "codex-child", "cwd": "{dir}", "parent_thread_id": "codex-new"}}}}""",
    r"""{"type": "response_item", "payload": {"type": "message", "role": "user", "content": "child", "timestamp": "2026-03-01T00:00:00Z"}}"""
  ])?
  let codex = tool(home, ["inspect", "codex", "latest", "--dir", dir, "--json"])?
  expect(codex.code == 0 and view.text_member(view.member(json.decode(codex.out)?, "session"), "id") == "codex-new",
         f"codex latest: {codex.code} {codex.err} {codex.out}")?
  jsonl(fp"{home}/.pi/agent/sessions/p/2026-01-01_pi-old.jsonl", [
    f"""{{"type": "session", "id": "pi-old", "cwd": "{dir}", "parentSession": null}}""",
    r"""{"type": "message", "timestamp": "2026-01-01T00:00:00Z", "message": {"role": "user", "content": [{"type": "text", "text": "old"}]}}"""
  ])?
  jsonl(fp"{home}/.pi/agent/sessions/p/2026-01-01_pi-new.jsonl", [
    f"""{{"type": "session", "id": "pi-new", "cwd": "{dir}", "parentSession": null}}""",
    r"""{"type": "message", "timestamp": "2026-02-01T00:00:00Z", "message": {"role": "user", "content": [{"type": "text", "text": "new"}]}}"""
  ])?
  jsonl(fp"{home}/.pi/agent/sessions/p/2026-01-01_pi-child.jsonl", [
    f"""{{"type": "session", "id": "pi-child", "cwd": "{dir}", "parentSession": "pi-new"}}""",
    r"""{"type": "message", "timestamp": "2026-03-01T00:00:00Z", "message": {"role": "user", "content": [{"type": "text", "text": "child"}]}}"""
  ])?
  jsonl(fp"{home}/.pi/agent/sessions/p/2026-01-01_pi-empty.jsonl", [
    f"""{{"type": "session", "id": "pi-empty", "cwd": "{dir}", "parentSession": ""}}""",
    r"""{"type": "message", "timestamp": "2026-04-01T00:00:00Z", "message": {"role": "user", "content": [{"type": "text", "text": "empty parent"}]}}"""
  ])?
  let pi = tool(home, ["inspect", "pi", "latest", "--dir", dir, "--json"])?
  expect(pi.code == 0 and view.text_member(view.member(json.decode(pi.out)?, "session"), "id") == "pi-new",
         f"pi latest: {pi.code} {pi.err} {pi.out}")?
  database(fp"{home}/.local/share/devin/cli/sessions.db", [
    r"""create table sessions(id text, working_directory text, last_activity_at integer, parent_id text)""",
    f"""insert into sessions values('devin-old', '{dir}', 100, null)""",
    f"""insert into sessions values('devin-new', '{dir}', 200, null)""",
    f"""insert into sessions values('devin-child', '{dir}', 300, 'devin-new')"""
  ])?
  for session in ["devin-old", "devin-new", "devin-child"] {
    let transcript = fp"{home}/.local/share/devin/cli/transcripts/{session}.json"
    transcript.parent().mkdir(true)?
    let stamp = if session == "devin-old" { "2026-01-01T00:00:00Z" } else if session == "devin-new" {
      "2026-02-01T00:00:00Z"
    } else { "2026-03-01T00:00:00Z" }
    transcript.write(f"""{{"session_id": "{session}", "workspace": "{dir}", "steps": [{{"source": "user", "message": "hello", "timestamp": "{stamp}"}}]}}""")?
  }
  let devin = tool(home, ["inspect", "devin", "latest", "--dir", dir, "--json"])?
  expect(devin.code == 0 and view.text_member(view.member(json.decode(devin.out)?, "session"), "id") == "devin-new",
         f"devin latest: {devin.code} {devin.err} {devin.out}")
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
  expect(!("ghp_abcdefghijklmnop" in text) and "token=[redacted]" in text, "redaction")?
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

proc xfx_tool(home: Path, env_words: Map[Str], words: List[Str]) -> Result[Run, Error] {
  tool(home, words, overlay: env_words)
}

proc xfx_inspect(home: Path, env_words: Map[Str], identifier: Str) -> Result[Any, Error] {
  let ran = xfx_tool(home, env_words, ["inspect", "xfx", identifier, "--json"])?
  expect(ran.code == 0, f"inspect xfx {identifier}: exit {ran.code}: {ran.err}")?
  json.decode(ran.out)
}

proc xfx_fixtures_validate_and_normalize() -> Result[Unit, Error] {
  let home = fresh("xfx-fixtures")?
  let env_words = fake_stores(home)?
  let fixtures_list = [
    {name: "positive", id: "a1b2c3d4e5f60718293a4b5c6d7e8f90"},
    {name: "truncated", id: "b2c3d4e5f60718293a4b5c6d7e8f90a1"},
    {name: "unknown-values", id: "c3d4e5f60718293a4b5c6d7e8f90a1b2"},
    {name: "aborted", id: "d4e5f60718293a4b5c6d7e8f90a1b2c3"},
    {name: "permissions", id: "e5f60718293a4b5c6d7e8f90a1b2c3d4"},
    {name: "code-mode", id: "f60718293a4b5c6d7e8f90a1b2c3d4e5"},
    {name: "xd-waiting-unknown-effect", id: "0718293a4b5c6d7e8f90a1b2c3d4e5f6"},
    {name: "legacy-provenance", id: "18293a4b5c6d7e8f90a1b2c3d4e5f607"}
  ]
  for entry in fixtures_list { install_fixture(home, entry.id, entry.name)? }

  let positive = xfx_inspect(home, env_words, "a1b2c3d4e5f60718293a4b5c6d7e8f90") ?
  expect(view.text_member(positive, "harness") == "xfx", "xfx harness")?
  expect(view.text_member(view.member(positive, "session"), "provenance") == "xfx", "xfx provenance")?
  expect(view.text_member(view.member(positive, "session"), "workspace") == "/repo", "xfx workspace")?
  expect(kinds(positive) == ["message", "message", "tool_call", "tool_result"], "xfx kinds " + kinds(positive).join(separator: ","))?
  expect(view.elements(view.member(positive, "usage")).len() == 2, "xfx usage rows")?
  expect(view.elements(view.member(positive, "tool_calls")).len() == 1, "xfx tool call rows")?
  let permission = view.member(view.elements(view.member(positive, "tool_calls"))[0], "permission")
  expect(view.text_member(permission, "decision") == "allow" and view.text_member(permission, "outcome") == "allowed", "xfx permission")?
  expect(view.elements(view.member(positive, "skills")).len() == 1 and view.elements(view.member(positive, "lifecycle")).len() == 1, "xfx skills and lifecycle")?
  expect(view.elements(view.member(positive, "xd")).is_empty(), "xfx xd empty")?
  let first_event = events_of(positive)[0]
  expect(view.text_member(first_event, "timestamp") == "2026-12-26T10:00:01Z", "xfx event timestamp " + (view.text_member(first_event, "timestamp") ?? "null"))?
  expect(view.text_member(view.member(positive, "session"), "updated_at") == "2026-12-26T10:05:00Z",
         "xfx session updated_at " + (view.text_member(view.member(positive, "session"), "updated_at") ?? "null"))?

  let truncated = xfx_inspect(home, env_words, "b2c3d4e5f60718293a4b5c6d7e8f90a1") ?
  let truncated_events = events_of(truncated)
  expect(view.is_true(view.member(truncated_events[1], "truncated")), "truncated flag")?
  expect(view.text_member(view.member(truncated, "session"), "worktree") == "/repo/.work/wt/truncated", "worktree")?
  let truncated_unknowns = [view.string(item) ?? "" for item in view.elements(view.member(truncated, "unknowns"))]
  expect("1 entries carry only a text digest" in truncated_unknowns, "digest-only unknown: " + truncated_unknowns.join(separator: "; "))?

  let unknown = xfx_inspect(home, env_words, "c3d4e5f60718293a4b5c6d7e8f90a1b2") ?
  let unknown_usage = view.elements(view.member(unknown, "usage"))[0]
  expect(view.member(unknown_usage, "input_tokens") == null and view.member(unknown_usage, "cache_read_tokens") == null, "unknown tokens stay null")?
  let unknown_unknowns = [view.string(item) ?? "" for item in view.elements(view.member(unknown, "unknowns"))]
  expect("workspace not recorded" in unknown_unknowns, "unknown workspace")?
  expect("1 model requests carry unknown fields" in unknown_unknowns, "unknown usage note: " + unknown_unknowns.join(separator: "; "))?
  expect(view.elements(view.member(unknown, "tool_calls"))[0].require(Map[Any])?.get("permission")?.require(Map[Any])?.get("outcome")? == "pending", "pending ask")?

  let aborted = xfx_inspect(home, env_words, "d4e5f60718293a4b5c6d7e8f90a1b2c3") ?
  let aborted_events = events_of(aborted)
  let uncommitted = [item for item in aborted_events if view.member(item, "committed") == false]
  expect(uncommitted.len() == 2, f"uncommitted entries: {uncommitted.len()}")?
  let aborted_usage = view.elements(view.member(aborted, "usage"))
  let purposes = [view.text_member(item, "purpose") ?? "" for item in aborted_usage]
  expect(purposes == ["primary", "auxiliary", "compaction", "aborted", "interrupted"], "purposes " + purposes.join(separator: ","))?
  expect(view.text_member(view.member(aborted, "lineage"), "resumed_from") == "ffffffffffffffffffffffffffffffff", "resumed_from")?

  let permissions = xfx_inspect(home, env_words, "e5f60718293a4b5c6d7e8f90a1b2c3d4") ?
  let decisions = [view.text_member(view.member(item, "permission"), "decision") ?? "" for item in view.elements(view.member(permissions, "tool_calls"))]
  let outcomes = [view.text_member(view.member(item, "permission"), "outcome") ?? "" for item in view.elements(view.member(permissions, "tool_calls"))]
  expect(decisions == ["allow", "deny", "ask", "ask", "guard_reject", "stop"], "decisions " + decisions.join(separator: ","))?
  expect(outcomes == ["allowed", "denied", "allowed", "pending", "denied", "stopped"], "outcomes " + outcomes.join(separator: ","))?

  let code_mode = xfx_inspect(home, env_words, "f60718293a4b5c6d7e8f90a1b2c3d4e5") ?
  let mode_events = events_of(code_mode)
  expect(view.text_member(mode_events[2], "origin") == "script", "script origin")?
  let skills = view.elements(view.member(code_mode, "skills"))
  expect(skills.len() == 3 and view.integer(view.member(skills[2], "waits")) == 2, "code mode waits")?

  let waiting = xfx_inspect(home, env_words, "0718293a4b5c6d7e8f90a1b2c3d4e5f6") ?
  let tasks = view.elements(view.member(waiting, "xd"))
  expect(tasks.len() == 2 and view.text_member(tasks[0], "task_id") == "task-wait-1", "embedded xd")?
  let waiting_state = view.member(tasks[0], "waiting")
  expect(view.text_member(waiting_state, "signals") == null and view.elements(view.member(waiting_state, "signals")).len() == 1, "waiting signals")?
  let states = [view.text_member(item, "state") ?? "" for item in view.elements(view.member(tasks[0], "effects"))]
  expect(states == ["applied", "unknown", "doubt", "resolved"], "effect states " + states.join(separator: ","))?

  let legacy = xfx_inspect(home, env_words, "18293a4b5c6d7e8f90a1b2c3d4e5f607") ?
  expect(view.text_member(view.member(legacy, "session"), "provenance") == "legacy", "legacy provenance")?
  expect(view.text_member(view.member(legacy, "session"), "store_root") == "/home/me/.fx", "legacy store root")?
  Ok()
}

proc xfx_seconds_fallback_and_missing_store() -> Result[Unit, Error] {
  let home = fresh("xfx-seconds")?
  let env_words = fake_stores(home)?
  let session_id = "31415926535897932384626433832795"
  let seconds_doc = r"""{"schema":"session.observe/v1","version":1,"session":{"id":"@ID@","store_root":"/state","provenance":"xfx","workspace":{"cwd":"/repo","worktree":null},"lineage":{"parent_id":null,"relation":null,"resumed_from":null},"producer":{"harness":"xfx","version":"0.0.21"},"created_at":null,"updated_at":1798287000},"entries":[],"usage":[{"request_id":"r-1","model":"m","effort":"low","purpose":"primary","turn_id":1,"timestamp":null,"input_tokens":10,"output_tokens":2,"reasoning_tokens":null,"cache_read_tokens":null,"cache_write_tokens":null,"cache_epoch":null,"status":"completed","unknown":["reasoning_tokens","cache_read_tokens","cache_write_tokens"]}],"tool_calls":[],"skills":[],"lifecycle":[],"xd":[],"xd_error":null}""".replace("@ID@", with: session_id)
  install_document(home, session_id, seconds_doc)?
  state_session(home, session_id)?
  let window = ["--since", "2026-12-26T09:00:00Z", "--until", "2026-12-26T13:00:00Z"]
  let cost_run = tool(home, ["cost", "xfx", @window, "--json"], overlay: env_words)?
  expect(cost_run.code == 0, f"seconds cost: {cost_run.code} {cost_run.err}")?
  let report = json.decode(cost_run.out)?
  expect(view.integer(view.member(report, "session_timestamp_fallback_calls")) == 1 and
         view.integer(view.member(report, "unknown_timestamp_calls")) == 0, "seconds fallback: " + cost_run.out)?
  let models = view.elements(view.member(report, "models"))
  expect(models.len() == 1 and view.integer(view.member(view.member(models[0], "totals"), "calls")) == 1, "seconds model: " + cost_run.out)?
  let scan_run = tool(home, ["scan", "xfx", @window, ".session.id"], overlay: env_words)?
  expect(scan_run.code == 0 and scan_run.out.trim() == session_id, f"seconds scan: {scan_run.code} {scan_run.out} {scan_run.err}")?

  let bare = fresh("xfx-bare")?
  let missing_scan = tool(bare, ["scan", "xfx", "--since", "2026-12-26T09:00:00Z", ".session.id"])?
  expect(missing_scan.code == 1 and "no XFX session store" in missing_scan.err, f"missing scan: {missing_scan.code} {missing_scan.err}")?
  let missing_cost = tool(bare, ["cost", "xfx", "--since", "2026-12-26T09:00:00Z", "--json"])?
  expect(missing_cost.code == 1 and "no XFX session store" in missing_cost.err, f"missing cost: {missing_cost.code} {missing_cost.err}")?
  fp"{bare}/.local/state/xfx/sessions".mkdir(true)?
  fp"{bare}/.local/state/xfx/sessions/v2".write("not a directory\n")?
  let unreadable = tool(bare, ["scan", "xfx", "--since", "2026-12-26T09:00:00Z", ".session.id"])?
  expect(unreadable.code == 1 and "no XFX session store" in unreadable.err, f"unreadable scan: {unreadable.code} {unreadable.err}")?
  Ok()
}

proc xfx_errors_and_version_mismatch() -> Result[Unit, Error] {
  let home = fresh("xfx-errors")?
  let env_words = fake_stores(home)?
  let positive = load_fixture("positive")?
  let mismatched = positive.replace("a1b2c3d4e5f60718293a4b5c6d7e8f90", with: "other")
  install_document(home, "mismatch", mismatched)?
  install_fixture(home, "293a4b5c6d7e8f90a1b2c3d4e5f60718", "version-mismatch")?
  fp"{home}/observation-fixtures/malformed.json".write(r"""{"schema": "session.observe/v1", "version": 1}""")?
  let missing = xfx_tool(home, env_words, ["inspect", "xfx", "missing"])?
  expect(missing.code == 1 and "session not found" in missing.err, f"missing: {missing.code} {missing.err}")?
  let version = xfx_tool(home, env_words, ["inspect", "xfx", "293a4b5c6d7e8f90a1b2c3d4e5f60718"])?
  expect(version.code == 1 and "unsupported session observation schema" in version.err, f"version: {version.code} {version.err}")?
  let mismatch = xfx_tool(home, env_words, ["inspect", "xfx", "mismatch"])?
  expect(mismatch.code == 1 and "xfx observation records other, not mismatch" in mismatch.err, f"mismatch: {mismatch.code} {mismatch.err}")?
  let malformed = xfx_tool(home, env_words, ["inspect", "xfx", "malformed"])?
  expect(malformed.code == 1 and "missing field" in malformed.err, f"malformed: {malformed.code} {malformed.err}")?
  let bad_id = xfx_tool(home, env_words, ["inspect", "xfx", "../bad"])?
  expect(bad_id.code == 2 and "invalid session ID" in bad_id.err, f"bad id: {bad_id.code} {bad_id.err}")?
  let no_exec_home = fresh("xfx-no-exec")?
  let no_exec = tool(no_exec_home, ["inspect", "xfx", "missing"], overlay: {PATH: "/usr/bin:/bin"})?
  expect(no_exec.code == 1 and "xfx executable not found on PATH" in no_exec.err, f"no xfx: {no_exec.code} {no_exec.err}")?
  Ok()
}

proc xfx_latest_handoff_and_state_home() -> Result[Unit, Error] {
  let home = fresh("xfx-latest")?
  let repo = fresh("xfx-latest-repo")?
  let env_words = fake_stores(home)?
  let positive = load_fixture("positive")?
  let aborted = load_fixture("aborted")?
  let code_mode = load_fixture("code-mode")?
  let newer = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let newest = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  let child = "cccccccccccccccccccccccccccccccc"
  let custom = "dddddddddddddddddddddddddddddddd"
  let repo_text = repo.display()
  let older_doc = positive.replace("a1b2c3d4e5f60718293a4b5c6d7e8f90", with: newer).replace("/repo", with: repo_text)
  let newer_doc = aborted.replace("d4e5f60718293a4b5c6d7e8f90a1b2c3", with: newest).replace("/repo", with: repo_text)
  let child_doc = code_mode.replace("f60718293a4b5c6d7e8f90a1b2c3d4e5", with: child).replace("/repo", with: repo_text)
    .replace("\"relation\": null", with: "\"relation\": \"subagent\"")
    .replace("\"parent_id\": null", with: "\"parent_id\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"")
  let custom_doc = positive.replace("a1b2c3d4e5f60718293a4b5c6d7e8f90", with: custom).replace("/repo", with: repo_text)
  install_document(home, newer, older_doc)?
  install_document(home, newest, newer_doc)?
  install_document(home, child, child_doc)?
  install_document(home, custom, custom_doc)?
  for id in [newer, newest, child] { state_session(home, id)? }
  let latest = xfx_tool(home, env_words, ["inspect", "xfx", "latest", "--dir", repo_text, "--json"])?
  expect(latest.code == 0, f"xfx latest: {latest.code} {latest.err}")?
  expect(view.text_member(view.member(json.decode(latest.out)?, "session"), "id") == newest, "xfx latest id")?

  let custom_root = fp"{home}/custom-state"
  fp"{custom_root}/sessions/v2/{custom}".mkdir(true)?
  var override = env_words
  override["XFX_STATE_HOME"] = custom_root.display()
  let overridden = tool(home, ["inspect", "xfx", "latest", "--dir", repo_text, "--json"], overlay: override)?
  expect(overridden.code == 0, f"override latest: {overridden.code} {overridden.err}")?
  expect(view.text_member(view.member(json.decode(overridden.out)?, "session"), "id") == custom, "XFX_STATE_HOME override")?

  let draft = xfx_tool(home, env_words, ["handoff", "xfx", newer])?
  expect(draft.code == 0 and "# Session handoff: xfx " + newer in draft.out, f"handoff: {draft.code} {draft.err}")?
  expect("token=[redacted]" in draft.out, "handoff redaction")?
  let aborted_draft = xfx_tool(home, env_words, ["handoff", "xfx", newest])?
  expect(aborted_draft.code == 0 and "(uncommitted)" in aborted_draft.out, "handoff uncommitted")?
  let missing = xfx_tool(home, env_words, ["handoff", "xfx", "missing"])?
  expect(missing.code == 1 and "session not found" in missing.err, f"handoff missing: {missing.code} {missing.err}")?
  Ok()
}

proc xfx_cost_counts_each_request_once_and_separately() -> Result[Unit, Error] {
  let home = fresh("xfx-cost")?
  let env_words = fake_stores(home)?
  let positive = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
  let aborted = "d4e5f60718293a4b5c6d7e8f90a1b2c3"
  let duplicate = "cccccccccccccccccccccccccccccc01"
  let unknown = "c3d4e5f60718293a4b5c6d7e8f90a1b2"
  install_fixture(home, positive, "positive")?
  install_fixture(home, aborted, "aborted")?
  install_fixture(home, unknown, "unknown-values")?
  let copied = load_fixture("positive")?.replace(positive, with: duplicate)
  install_document(home, duplicate, copied)?
  for id in [positive, aborted, duplicate, unknown] { state_session(home, id)? }
  let window = ["cost", "xfx", "--since", "2026-12-26T09:00:00Z", "--until", "2026-12-26T13:00:00Z"]
  let exact = tool(home, [@window, "--json"], overlay: env_words)?
  expect(exact.code == 0, f"cost xfx: {exact.code} {exact.err}")?
  let report = json.decode(exact.out)?
  expect(view.text_member(report, "harness") == "xfx", "cost harness")?
  expect(view.integer(view.member(report, "duplicates_skipped")) == 2, "duplicate skipped: " + exact.out)?
  expect(view.integer(view.member(report, "unknown_timestamp_calls")) == 1, "unknown timestamps: " + exact.out)?
  expect(view.integer(view.member(report, "session_timestamp_fallback_calls")) == 0, "fallback timestamps: " + exact.out)?
  let models = view.elements(view.member(report, "models"))
  expect(models.len() == 1, f"models: {models.len()} {exact.out}")?
  let model = models[0]
  let totals = view.member(model, "totals")
  expect(view.integer(view.member(totals, "calls")) == 7, "total calls: " + exact.out)?
  expect(view.integer(view.member(totals, "input_tokens")) == 1160 and view.integer(view.member(totals, "output_tokens")) == 131,
         "token totals: " + exact.out)?
  let unknowns = view.member(totals, "unknown")
  expect(view.integer(view.member(unknowns, "reasoning_tokens")) == 2 and
         view.integer(view.member(unknowns, "cache_read_tokens")) == 1 and
         view.integer(view.member(unknowns, "cache_write_tokens")) == 1, "unknown counts: " + exact.out)?
  let purposes = view.elements(view.member(model, "purposes"))
  var counts: Map[Int] = {}
  for item in purposes {
    counts[view.text_member(item, "purpose") ?? ""] = view.integer(view.member(view.member(item, "totals"), "calls")) ?? -1
  }
  expect(counts.get("primary")? == 2 and counts.get("auxiliary")? == 2 and counts.get("compaction")? == 1 and
         counts.get("aborted")? == 1 and counts.get("interrupted")? == 1, "purpose counts: " + exact.out)?
  expect(view.elements(view.member(model, "sessions")).len() == 2, "sessions: " + exact.out)?
  let shown = tool(home, window, overlay: env_words)?
  expect(shown.code == 0 and "aborted: calls 1" in shown.out and "interrupted: calls 1" in shown.out and
         "compaction: calls 1" in shown.out, f"cost text: {shown.out} {shown.err}")?
  let empty = tool(home, ["cost", "xfx", "--since", "2027-01-01T00:00:00Z"], overlay: env_words)?
  expect(empty.code == 0 and empty.out == "no model requests in this window\n", f"empty xfx cost: {empty.out} {empty.err}")?
  let fallback_home = fresh("xfx-cost-fallback")?
  let fallback_words = fake_stores(fallback_home)?
  let fallback_doc = load_fixture("unknown-values")?.replace("\"updated_at\": null", with: "\"updated_at\": 1798287000000")
  install_document(fallback_home, unknown, fallback_doc)?
  state_session(fallback_home, unknown)?
  let fallback = tool(fallback_home, [@window, "--json"], overlay: fallback_words)?
  expect(fallback.code == 0, f"fallback cost: {fallback.code} {fallback.err}")?
  let fallback_report = json.decode(fallback.out)?
  expect(view.integer(view.member(fallback_report, "session_timestamp_fallback_calls")) == 1 and
         view.integer(view.member(fallback_report, "unknown_timestamp_calls")) == 0, "fallback counting: " + fallback.out)?
  let fallback_models = view.elements(view.member(fallback_report, "models"))
  expect(fallback_models.len() == 1 and view.text_member(fallback_models[0], "model") == "unknown", "fallback model: " + fallback.out)?
  expect(view.integer(view.member(view.member(fallback_models[0], "totals"), "calls")) == 1, "fallback calls: " + fallback.out)?
  Ok()
}

proc xfx_scan_reads_structured_documents() -> Result[Unit, Error] {
  let home = fresh("xfx-scan")?
  let env_words = fake_stores(home)?
  let positive = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
  let aborted = "d4e5f60718293a4b5c6d7e8f90a1b2c3"
  install_fixture(home, positive, "positive")?
  install_fixture(home, aborted, "aborted")?
  for id in [positive, aborted] { state_session(home, id)? }
  let all = tool(home, ["scan", "xfx", "--since", "2026-12-26T09:00:00Z", ".session.id"], overlay: env_words)?
  expect(all.code == 0 and all.out == positive + "\n" + aborted + "\n", f"scan xfx: {all.code} {all.out} {all.err}")?
  expect("read 2 sessions" in all.err, "scan count: " + all.err)?
  let early = tool(home, ["scan", "xfx", "--since", "2026-12-26T09:00:00Z", "--until", "2026-12-26T11:00:00Z", ".session.id"],
                   overlay: env_words)?
  expect(early.code == 0 and early.out == positive + "\n", f"scan until: {early.out} {early.err}")?
  let filtered = tool(home, ["scan", "xfx", "--since", "2026-12-26T09:00:00Z",
                             ".usage[] | select(.purpose == \"aborted\") | .request_id"], overlay: env_words)?
  expect(filtered.code == 0 and filtered.out == "req-abort\n", f"scan filter: {filtered.out} {filtered.err}")?
  for refused in [["scan", "xfx", "--since", "2026-12-26T09:00:00Z", "--match", "x", ".session.id"],
                  ["scan", "xfx", "--since", "2026-12-26T09:00:00Z", "[inputs]"]] {
    let ran = tool(home, refused, overlay: env_words)?
    expect(ran.code == 2, refused.join(separator: " ") + f": {ran.code} {ran.err}")?
  }
  Ok()
}

proc xd_task_view_reads_observe_jsonl() -> Result[Unit, Error] {
  let home = fresh("xd-view")?
  let env_words = fake_stores(home)?
  fp"{home}/observation-fixtures/observe.jsonl".write(fp"{golden}/xd/observe.jsonl".read_text()?)?
  let store = fp"{home}/.local/state/xd/interactive.sqlite"
  store.parent().mkdir(true)?
  store.write("fixture")?
  let found = tool(home, ["inspect", "xd", "task-wait-1", "--json"], overlay: env_words)?
  expect(found.code == 0, f"xd inspect: {found.code} {found.err}")?
  let document = json.decode(found.out)?
  expect(view.text_member(document, "harness") == "xd" and view.text_member(document, "store") == store.display(), "xd header")?
  let task = view.member(document, "task")
  expect(view.text_member(task, "task_id") == "task-wait-1" and view.text_member(task, "phase") == "sleeping", "xd task")?
  let effects = view.elements(view.member(task, "effects"))
  let states = [view.text_member(item, "state") ?? "" for item in effects]
  expect(states == ["applied", "unknown", "doubt", "resolved"], "xd effect states " + states.join(separator: ","))?
  expect(view.text_member(view.member(task, "waiting"), "parked") == null and view.is_true(view.member(view.member(task, "waiting"), "parked")), "xd waiting")?
  expect(view.integer(view.member(view.member(task, "recovery"), "generation")) == 4, "xd recovery")?
  let unknowns = [view.string(item) ?? "" for item in view.elements(view.member(document, "unknowns"))]
  expect("workspace not recorded by xd" in unknowns, "xd unknowns")?
  let shown = tool(home, ["inspect", "xd", "task-wait-1"], overlay: env_words)?
  expect(shown.code == 0 and "harness: xd" in shown.out and "task: task-wait-1" in shown.out and
         "effects: 4 (1 unknown)" in shown.out, f"xd text: {shown.code} {shown.out} {shown.err}")?
  let missing = tool(home, ["inspect", "xd", "missing"], overlay: env_words)?
  expect(missing.code == 1 and "no xd task missing was found" in missing.err, f"xd missing: {missing.code} {missing.err}")?
  let latest = tool(home, ["inspect", "xd", "latest"], overlay: env_words)?
  expect(latest.code == 1 and "xd tasks do not record a workspace" in latest.err, f"xd latest: {latest.code} {latest.err}")?
  let no_store_home = fresh("xd-nostore")?
  let no_words = fake_stores(no_store_home)?
  let no_store = tool(no_store_home, ["inspect", "xd", "task-wait-1"], overlay: no_words)?
  expect(no_store.code == 1 and "xd store is missing" in no_store.err, f"xd no store: {no_store.code} {no_store.err}")?
  let handoff = tool(home, ["handoff", "xd", "task-wait-1"], overlay: env_words)?
  expect(handoff.code == 2 and "invalid choice" in handoff.err, f"xd handoff: {handoff.code} {handoff.err}")?
  let no_exec_home = fresh("xd-no-exec")?
  let no_exec_store = fp"{no_exec_home}/.local/state/xd/interactive.sqlite"
  no_exec_store.parent().mkdir(true)?
  no_exec_store.write("fixture")?
  let no_exec = tool(no_exec_home, ["inspect", "xd", "task-wait-1"], overlay: {PATH: "/usr/bin:/bin"})?
  expect(no_exec.code == 1 and "xd.xsh executable not found on PATH" in no_exec.err, f"no xd.xsh: {no_exec.code} {no_exec.err}")?
  Ok()
}

proc xfx_readers_preserve_legacy_history() -> Result[Unit, Error] {
  let home = fresh("xfx-preserve")?
  let repo = fresh("xfx-preserve-repo")?
  let env_words = fake_stores(home)?
  let fx_log = fp"{home}/.fx/sessions/v2/legacyfx/log.jsonl"
  let pi_log = fp"{home}/.pi/agent/sessions/p/2026-01-01_pi.jsonl"
  let codex_log = fp"{home}/.codex/sessions/2026/01/01/rollout-a.jsonl"
  jsonl(fx_log, [r"""{"v":1,"seq":1,"ts":1700000000000,"kind":"session_created","id":"legacyfx","workspace":"/repo","role":"root"}"""])?
  jsonl(pi_log, [r"""{"type":"session","id":"pi","cwd":"/repo","parentSession":null}"""])?
  jsonl(codex_log, [r"""{"type":"session_meta","payload":{"id":"codex"}}"""])?
  let fx_before = fx_log.read_text()?
  let pi_before = pi_log.read_text()?
  let codex_before = codex_log.read_text()?
  let session_id = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
  let repo_text = repo.display()
  let doc = load_fixture("positive")?.replace("/repo", with: repo_text)
  install_document(home, session_id, doc)?
  let legacy_doc = load_fixture("legacy-provenance")?.replace("18293a4b5c6d7e8f90a1b2c3d4e5f607", with: "legacyfx")
    .replace("/repo", with: repo_text)
  install_document(home, "legacyfx", legacy_doc)?
  state_session(home, session_id)?
  let inspected = xfx_tool(home, env_words, ["inspect", "xfx", session_id, "--json"])?
  expect(inspected.code == 0, f"preserve inspect: {inspected.code} {inspected.err}")?
  let latest = xfx_tool(home, env_words, ["inspect", "xfx", "latest", "--dir", repo_text, "--json"])?
  expect(latest.code == 0, f"preserve latest: {latest.code} {latest.err}")?
  let draft = xfx_tool(home, env_words, ["handoff", "xfx", session_id])?
  expect(draft.code == 0, f"preserve handoff: {draft.code} {draft.err}")?
  let cost = xfx_tool(home, env_words, ["cost", "xfx", "--since", "2026-12-26T09:00:00Z"])?
  expect(cost.code == 0, f"preserve cost: {cost.code} {cost.err}")?
  let scanned = xfx_tool(home, env_words, ["scan", "xfx", "--since", "2026-12-26T09:00:00Z", ".session.id"])?
  expect(scanned.code == 0, f"preserve scan: {scanned.code} {scanned.err}")?
  expect(fx_log.read_text()? == fx_before, "legacy FX history changed")?
  expect(pi_log.read_text()? == pi_before, "legacy Pi history changed")?
  expect(codex_log.read_text()? == codex_before, "legacy Codex history changed")?
  let fx_read = xfx_tool(home, env_words, ["inspect", "fx", "legacyfx"])?
  expect(fx_read.code == 0 and fx_read.out != "", f"legacy FX reader: {fx_read.code} {fx_read.err}")?
  Ok()
}

proc pi_fixture(home: Path, identifier: Str, workspace: Str) -> Result[Path, Error] {
  let file = fp"{home}/.pi/agent/sessions/p/2026-12-20_{identifier}.jsonl"
  let text = fp"{golden}/pi/session.jsonl".read_text()?.replace("01a2148f-e088-72f4-9741-9a034070601c", with: identifier)
    .replace("/repo", with: workspace)
  jsonl(file, text.trim().split("\n"))?
  Ok(file)
}

proc pi_exact_latest_and_handoff_fixture() -> Result[Unit, Error] {
  let home = fresh("pi-handoff")?
  let repo = fresh("pi-handoff-repo")?
  let dir = repo.display()
  let identifier = "01a2148f-e088-72f4-9741-9a034070601c"
  let main = pi_fixture(home, identifier, dir)?
  jsonl(fp"{home}/.pi/agent/sessions/p/2026-12-19T00-00-00-000Z_pi-old.jsonl", [
    f"""{{"type":"session","version":3,"id":"pi-old","timestamp":"2026-12-19T00:00:00.000Z","cwd":"{dir}","parentSession":null}}""",
    r"""{"type":"message","id":"u0","parentId":null,"timestamp":"2026-12-19T00:00:01.000Z","message":{"role":"user","content":[{"type":"text","text":"old"}]}}"""
  ])?
  let found = inspect(home, "pi", identifier)?
  let session = view.member(found, "session")
  expect(view.text_member(session, "workspace") == dir, "pi workspace")?
  expect(view.text_member(session, "transcript") == main.display(), "pi transcript")?
  expect(kinds(found) == ["message", "message", "tool_call", "tool_result", "message"], "pi kinds " + kinds(found).join(separator: ","))?
  expect(view.integer(view.member(view.member(session, "extent"), "records")) == 5, "pi records")?
  expect(view.text_member(view.member(found, "lineage"), "relation") == "root", "pi lineage")?
  let latest = tool(home, ["inspect", "pi", "latest", "--dir", dir, "--json"])?
  expect(latest.code == 0, f"pi latest: {latest.code} {latest.err}")?
  expect(view.text_member(view.member(json.decode(latest.out)?, "session"), "id") == identifier, "pi latest id")?
  let draft = tool(home, ["handoff", "pi", identifier])?
  expect(draft.code == 0, draft.err)?
  expect("# Session handoff: pi " + identifier in draft.out, "handoff title")?
  expect("- Workspace: `" + dir + "`" in draft.out, "handoff workspace")?
  expect("token=[redacted]" in draft.out and !("ghp_abcdefghijklmnop" in draft.out), "handoff redaction")?
  expect("- `bash`: " in draft.out, "handoff tool call")?
  expect("- reported: ok" in draft.out, "handoff tool result")?
  expect("Done" in draft.out, "handoff assistant message")?
  let latest_draft = tool(home, ["handoff", "pi", "latest", "--dir", dir])?
  expect(latest_draft.code == 0 and "# Session handoff: pi " + identifier in latest_draft.out,
         f"handoff latest: {latest_draft.code} {latest_draft.err}")?
  let output = fp"{home}/private/pi-handoff.md"
  let written = tool(home, ["handoff", "pi", identifier, "--output", output.display()])?
  expect(written.code == 0 and output.read_text()? == draft.out, f"handoff output: {written.code} {written.err}")?
  expect(fs.stat(output)?.mode.bit_and(511) == 384, "handoff mode")?
  let plain = tool(home, ["inspect", "pi", identifier])?
  expect(plain.code == 0 and "harness: pi" in plain.out and "events: 5" in plain.out, f"pi text: {plain.code} {plain.out}")?
  Ok()
}

proc pi_scan_and_cost_keep_audit_coverage() -> Result[Unit, Error] {
  let home = fresh("pi-audit")?
  let repo = fresh("pi-audit-repo")?
  let dir = repo.display()
  let identifier = "01a2148f-e088-72f4-9741-9a034070601c"
  let _ = pi_fixture(home, identifier, dir)?
  let window = ["--since", "2026-12-20T16:54:58Z", "--until", "2026-12-20T18:00:00Z"]
  let scanned = tool(home, ["scan", "pi", @window, ".type"])?
  expect(scanned.code == 0, f"scan pi: {scanned.code} {scanned.err}")?
  expect(scanned.out == "session\nmodel_change\nmessage\nmessage\nmessage\n", "scan pi output: " + scanned.out)?
  expect("read 1 transcripts" in scanned.err, "scan pi count: " + scanned.err)?
  let matched = tool(home, ["scan", "pi", @window, "--match", "\"role\":\"assistant\"", ".id"])?
  expect(matched.code == 0 and matched.out == "a1\na2\n", f"scan pi match: {matched.code} {matched.out} {matched.err}")?
  let early = tool(home, ["scan", "pi", "--since", "2026-12-20T16:54:58Z", "--until", "2026-12-20T17:00:00Z", ".type"])?
  expect(early.code == 0 and early.out == "session\nmodel_change\nmessage\n", "scan pi until: " + early.out)?
  for refused in [["scan", "pi", ".type"], ["scan", "pi", @window, "[inputs]"], ["cost", "pi"], ["cost", "pi", @window, "--match", "x"]] {
    let ran = tool(home, refused)?
    expect(ran.code == 2, refused.join(separator: " ") + f": {ran.code} {ran.err}")?
  }
  let missing = fresh("pi-audit-missing")?
  let no_store = tool(missing, ["scan", "pi", @window, ".type"])?
  expect(no_store.code == 1 and "no session store" in no_store.err, f"scan pi missing: {no_store.code} {no_store.err}")?
  let no_cost = tool(missing, ["cost", "pi", @window])?
  expect(no_cost.code == 1 and "no session store" in no_cost.err, f"cost pi missing: {no_cost.code} {no_cost.err}")?

  jsonl(fp"{home}/.pi/agent/sessions/p/2026-12-20_pi-unknown.jsonl", [
    f"""{{"type":"session","version":3,"id":"pi-unknown","timestamp":"2026-12-20T16:50:00.000Z","cwd":"{dir}","parentSession":null}}""",
    r"""{"type":"message","id":"x1","parentId":null,"timestamp":"2026-12-20T17:10:00.000Z","message":{"role":"assistant","model":"deepseek-v4.1-flash","responseId":"resp_unknown_1","content":[{"type":"text","text":"partial"}],"usage":{"input":120,"output":null,"cacheRead":40}}}""",
    r"""{"type":"message","id":"x2","parentId":"x1","timestamp":"2026-12-20T17:11:00.000Z","message":{"role":"assistant","model":"deepseek-v4.1-flash","responseId":"resp_unknown_2","content":[{"type":"text","text":"no usage"}]}}""",
    r"""{"type":"message","id":"x3","parentId":"x2","message":{"role":"assistant","model":"deepseek-v4.1-flash","responseId":"resp_unknown_3","content":[{"type":"text","text":"no timestamp"}],"usage":{"input":5,"output":5}}}""",
    "{malformed",
    "null"
  ])?
  fp"{home}/.pi/agent/sessions/p/2026-12-20_copy.jsonl".write(fp"{home}/.pi/agent/sessions/p/2026-12-20_{identifier}.jsonl".read_text()?)?
  let no_jaq = fixture_bin(home, "jaq", "#!/bin/sh\nexit 127\n", home)?
  let exact = tool(home, ["cost", "pi", @window, "--json"], overlay: no_jaq)?
  expect(exact.code == 0, f"cost pi: {exact.code} {exact.err}")?
  let report = json.decode(exact.out)?
  expect(view.text_member(report, "harness") == "pi", "cost pi harness")?
  expect(view.integer(view.member(report, "duplicates_skipped")) == 2, "pi duplicates: " + exact.out)?
  expect(view.integer(view.member(report, "unknown_timestamp_calls")) == 1, "pi unknown timestamps: " + exact.out)?
  expect(view.integer(view.member(report, "missing_usage_calls")) == 1, "pi missing usage: " + exact.out)?
  let models = view.elements(view.member(report, "models"))
  expect(models.len() == 1 and view.text_member(models[0], "model") == "deepseek-v4.1-flash", "pi model: " + exact.out)?
  let totals = view.member(models[0], "totals")
  expect(view.integer(view.member(totals, "calls")) == 4, "pi calls: " + exact.out)?
  expect(view.integer(view.member(totals, "input_tokens")) == 1620 and view.integer(view.member(totals, "output_tokens")) == 260 and
         view.integer(view.member(totals, "reasoning_tokens")) == 100 and view.integer(view.member(totals, "cache_read_tokens")) == 440 and
         view.integer(view.member(totals, "cache_write_tokens")) == 50, "pi tokens: " + exact.out)?
  let unknowns = view.member(totals, "unknown")
  expect(view.integer(view.member(unknowns, "input_tokens")) == 1 and view.integer(view.member(unknowns, "output_tokens")) == 2 and
         view.integer(view.member(unknowns, "reasoning_tokens")) == 2 and view.integer(view.member(unknowns, "cache_read_tokens")) == 1 and
         view.integer(view.member(unknowns, "cache_write_tokens")) == 2, "pi unknown counts: " + exact.out)?
  let sessions = view.elements(view.member(models[0], "sessions"))
  expect(sessions.len() == 2, "pi sessions: " + exact.out)?
  expect(view.text_member(sessions[0], "session") == identifier and view.text_member(sessions[0], "workspace") == dir, "pi session: " + exact.out)?
  let shown = tool(home, ["cost", "pi", @window])?
  expect(shown.code == 0 and "deepseek-v4.1-flash: calls 4" in shown.out and
         "1 pi assistant messages record no usage object; their token fields stay unknown" in shown.out and
         "1 model requests have no recorded timestamp and are outside the window" in shown.out and
         "2 duplicate model requests skipped by request id" in shown.out, f"cost pi text: {shown.out} {shown.err}")?
  let empty = tool(home, ["cost", "pi", "--since", "2027-01-01T00:00:00Z"])?
  expect(empty.code == 0 and empty.out == "no model requests in this window\n", f"empty pi cost: {empty.out} {empty.err}")?
  Ok()
}

proc cost_rejects_invalid_utf8() -> Result[Unit, Error] {
  let home = fresh("cost-invalid-utf8")?
  let invalid = bytes.concat([bytes.from_text("{\"type\":\"message\",\"message\":\""), bytes.from_ints([255])?,
                              bytes.from_text("\"}\n")])
  let pi = fp"{home}/.pi/agent/sessions/p/invalid.jsonl"
  pi.parent().mkdir(true)?
  pi.write(invalid)?
  let codex = fp"{home}/.codex/sessions/rollout-invalid.jsonl"
  codex.parent().mkdir(true)?
  codex.write(b"{\"type\":\"event_msg\",\"payload\":\"\xff\"}\n")?
  for harness in ["pi", "codex"] {
    let ran = tool(home, ["cost", harness, "--since", "2026-12-20T00:00:00Z", "--json"])?
    expect(ran.code == 1, f"cost {harness} accepted invalid UTF-8: {ran.out} {ran.err}")?
  }
  let oversized = r"""{"timestamp":999999999999999999999999999999999999}""" + "\n"
  pi.write(oversized)?
  codex.write(oversized)?
  for harness in ["pi", "codex"] {
    let ran = tool(home, ["cost", harness, "--since", "2026-12-20T00:00:00Z", "--json"])?
    expect(ran.code == 1, f"cost {harness} accepted an oversized integer: {ran.out} {ran.err}")?
  }
  let extras = b"\"unused\":\"\xff\",\"ignored\":999999999999999999999999999999999999,"
  let prefix = bytes.concat([b"{malformed\n{\"timestamp\":\"2026-12-21T00:00:00Z\",", extras])
  pi.write(bytes.concat([prefix, b"\"type\":\"message\",\"message\":{\"role\":\"assistant\",\"model\":\"m\",\"usage\":{\"input\":1}}}\n"]))?
  codex.write(bytes.concat([prefix, b"\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":1}}}}\n"]))?
  for harness in ["pi", "codex"] {
    let ran = tool(home, ["cost", harness, "--since", "2026-12-20T00:00:00Z", "--json"])?
    expect(ran.code == 0 and "\"calls\": 1" in ran.out, f"cost {harness} lost a valid row: {ran.out} {ran.err}")?
  }
  Ok()
}

proc codex_cost_counts_each_token_count_once() -> Result[Unit, Error] {
  let home = fresh("codex-cost")?
  let repo = fresh("codex-cost-repo")?
  let dir = repo.display()
  let first = fp"{home}/.codex/sessions/2026/12/20/rollout-2026-12-20T17-00-00-codex-a.jsonl"
  jsonl(first, [
    f"""{{"timestamp":"2026-12-20T16:55:00Z","ordinal":0,"type":"session_meta","payload":{{"id":"codex-a","session_id":"codex-a","cwd":"{dir}"}}}}""",
    r"""{"timestamp":"2026-12-20T16:54:57Z","ordinal":1,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":9,"output_tokens":1}}}}""",
    r"""{"timestamp":"2026-12-20T17:00:00Z","ordinal":2,"type":"turn_context","payload":{"model":"gpt-6.1-terra"}}""",
    r"""{"timestamp":"2026-12-20T17:00:01Z","ordinal":3,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":100,"cached_input_tokens":40,"cache_write_input_tokens":10,"output_tokens":20,"reasoning_output_tokens":5}}}}""",
    r"""{"timestamp":"2026-12-20T17:01:00Z","ordinal":4,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":300,"cached_input_tokens":200,"cache_write_input_tokens":0,"output_tokens":30,"reasoning_output_tokens":7}}}}""",
    r"""{"timestamp":"2026-12-20T17:02:00Z","ordinal":5,"type":"turn_context","payload":{"model":"gpt-6-luna"}}""",
    r"""{"timestamp":"2026-12-20T17:02:01Z","ordinal":6,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":50,"cached_input_tokens":10,"output_tokens":5}}}}""",
    r"""{"timestamp":"2026-12-20T17:03:00Z","ordinal":7,"type":"event_msg","payload":{"type":"token_count","info":null}}""",
    r"""{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":999,"output_tokens":99}}}}""",
    r"""{"timestamp":"2026-12-20T18:00:00Z","ordinal":9,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":7,"output_tokens":7}}}}""",
    "{malformed",
    "null"
  ])?
  let copy = fp"{home}/.codex/archived_sessions/rollout-2026-12-20T17-00-00-codex-a.jsonl"
  jsonl(copy, [
    f"""{{"timestamp":"2026-12-20T16:55:00Z","ordinal":0,"type":"session_meta","payload":{{"id":"codex-a","session_id":"codex-a","cwd":"{dir}"}}}}""",
    r"""{"timestamp":"2026-12-20T17:00:00Z","ordinal":2,"type":"turn_context","payload":{"model":"gpt-6.1-terra"}}""",
    r"""{"timestamp":"2026-12-20T17:00:01Z","ordinal":3,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":100,"cached_input_tokens":40,"cache_write_input_tokens":10,"output_tokens":20,"reasoning_output_tokens":5}}}}"""
  ])?
  let archived = fp"{home}/.codex/archived_sessions/rollout-2026-11-01-codex-b.jsonl"
  jsonl(archived, [
    f"""{{"timestamp":"2026-12-20T17:05:00Z","ordinal":0,"type":"session_meta","payload":{{"session_id":"codex-b","cwd":"{dir}"}}}}""",
    r"""{"timestamp":"2026-12-20T17:05:01Z","ordinal":1,"type":"turn_context","payload":{"model":"gpt-6.1-terra"}}""",
    r"""{"timestamp":"2026-12-20T17:06:00Z","ordinal":2,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":1000,"cached_input_tokens":900,"cache_write_input_tokens":0,"output_tokens":100,"reasoning_output_tokens":10}}}}"""
  ])?
  let window = ["cost", "codex", "--since", "2026-12-20T16:54:58Z", "--until", "2026-12-20T18:00:00Z"]
  let no_jaq = fixture_bin(home, "jaq", "#!/bin/sh\nexit 127\n", home)?
  let exact = tool(home, [@window, "--json"], overlay: no_jaq)?
  expect(exact.code == 0, f"cost codex: {exact.code} {exact.err}")?
  let report = json.decode(exact.out)?
  expect(view.text_member(report, "harness") == "codex", "cost codex harness")?
  expect(view.integer(view.member(report, "duplicates_skipped")) == 1, "codex duplicates: " + exact.out)?
  expect(view.integer(view.member(report, "unknown_timestamp_calls")) == 1, "codex unknown timestamps: " + exact.out)?
  expect(view.integer(view.member(report, "missing_usage_calls")) == 1, "codex missing usage: " + exact.out)?
  let models = view.elements(view.member(report, "models"))
  expect([view.text_member(item, "model") ?? "" for item in models] == ["gpt-6-luna", "gpt-6.1-terra"], "codex models: " + exact.out)?
  let luna = view.member(models[0], "totals")
  expect(view.integer(view.member(luna, "calls")) == 2, "luna calls: " + exact.out)?
  expect(view.integer(view.member(luna, "input_tokens")) == 50 and view.integer(view.member(luna, "output_tokens")) == 5 and
         view.integer(view.member(luna, "reasoning_tokens")) == null and view.integer(view.member(luna, "cache_read_tokens")) == 10 and
         view.integer(view.member(luna, "cache_write_tokens")) == null, "luna tokens: " + exact.out)?
  let luna_unknowns = view.member(luna, "unknown")
  expect(view.integer(view.member(luna_unknowns, "input_tokens")) == 1 and view.integer(view.member(luna_unknowns, "output_tokens")) == 1 and
         view.integer(view.member(luna_unknowns, "reasoning_tokens")) == 2 and view.integer(view.member(luna_unknowns, "cache_read_tokens")) == 1 and
         view.integer(view.member(luna_unknowns, "cache_write_tokens")) == 2, "luna unknown counts: " + exact.out)?
  let terra = view.member(models[1], "totals")
  expect(view.integer(view.member(terra, "calls")) == 3, "terra calls: " + exact.out)?
  expect(view.integer(view.member(terra, "input_tokens")) == 1400 and view.integer(view.member(terra, "output_tokens")) == 150 and
         view.integer(view.member(terra, "reasoning_tokens")) == 22 and view.integer(view.member(terra, "cache_read_tokens")) == 1140 and
         view.integer(view.member(terra, "cache_write_tokens")) == 10, "terra tokens: " + exact.out)?
  let terra_unknowns = view.member(terra, "unknown")
  for name in ["input_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "cache_write_tokens"] {
    expect(view.integer(view.member(terra_unknowns, name)) == 0, "terra unknown " + name + ": " + exact.out)?
  }
  let terra_sessions = view.elements(view.member(models[1], "sessions"))
  expect(terra_sessions.len() == 2 and view.text_member(terra_sessions[0], "session") == "codex-a" and
         view.text_member(terra_sessions[0], "workspace") == dir and view.text_member(terra_sessions[1], "session") == "codex-b",
         "codex sessions: " + exact.out)?
  let shown = tool(home, window)?
  expect(shown.code == 0 and "gpt-6.1-terra: calls 3" in shown.out and "gpt-6-luna: calls 2" in shown.out and
         "session codex-b " + dir in shown.out and "1 duplicate token_count events skipped" in shown.out and
         "1 model requests have no recorded timestamp and are outside the window" in shown.out and
         "1 codex token_count events record no usage object; their token fields stay unknown" in shown.out,
         f"cost codex text: {shown.out} {shown.err}")?
  let empty = tool(home, ["cost", "codex", "--since", "2027-01-01T00:00:00Z"])?
  expect(empty.code == 0 and empty.out == "no model requests in this window\n", f"empty codex cost: {empty.out} {empty.err}")?
  let missing_home = fresh("codex-cost-missing")?
  let missing = tool(missing_home, ["cost", "codex", "--since", "2026-12-20T16:54:58Z"])?
  expect(missing.code == 1 and "no session store" in missing.err, f"cost codex missing: {missing.code} {missing.err}")?
  let invalid_home = fresh("codex-cost-invalid")?
  jsonl(fp"{invalid_home}/.codex/sessions/rollout-invalid.jsonl", [
    r"""{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":4}}}"""
  ])?
  let invalid = tool(invalid_home, [@window, "--json"], overlay: no_jaq)?
  expect(invalid.code == 1 and "invalid last_token_usage" in invalid.err, f"cost codex invalid usage: {invalid.code} {invalid.err}")?
  let help = tool(home, ["cost", "--help"])?
  expect(help.code == 0 and "{claude,codex,pi,xfx}" in help.out, f"cost help: {help.code} {help.err}")?
  Ok()
}

proc xd_fakes(home: Path, source_dir: Path) -> Result[Map[Str], Error] {
  source_dir.mkdir(true)?
  let env_words = fixture_bin(home, "xd.xsh", fp"{fixtures}/xd-fixture-cli.sh".read_text()?, source_dir)?
  let _ = fixture_bin(home, "xfx", fp"{fixtures}/xfx-fixture-observe.sh".read_text()?, source_dir)?
  Ok(env_words)
}

proc xd_command(home: Path, env_words: Map[Str], words: List[Str]) -> Result[Run, Error] {
  let extra = [f"{key}={value}" for {key, value} in env_words]
  let ran = run.capture --text env @UNSET HOME=$home USR_ADMISSION=off @extra xd.xsh @words
  Ok(Run(code: ran.status.exit_code()?, out: ran.stdout, err: ran.stderr))
}

proc xd_store_state(home: Path, state: Str) -> Result[Path, Error] {
  let store = fp"{home}/.local/state/xd/interactive.sqlite"
  store.parent().mkdir(true)?
  store.write("xd-fixture-store\n")?
  fp"{store}.xdstate".write(state)?
  Ok(store)
}

proc age_tree_old(location: Path, age_ms: Int) -> Result[Unit, Error] {
  for entry in fs.walk(location, gitignore: false, hidden: true)? {
    fs.set_times(entry.path, atime_ns: age_ms * 1000000, mtime_ns: age_ms * 1000000)?
  }
  fs.set_times(location, atime_ns: age_ms * 1000000, mtime_ns: age_ms * 1000000)?
  Ok(())
}

proc session_xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

proc cleanup_home(home: Path, env_words: Map[Str]) -> Result[Run, Error] {
  let extra = [f"{key}={value}" for {key, value} in env_words]
  let launcher = fp"{source}/dotfiles/base/.local/bin/cleanup-sessions"
  let ran = run.capture --text env @UNSET HOME=$home USR_ADMISSION=off SYNC_XSH_CACHE=$session_xsh_cache() @extra sh $launcher --before 2030-01-01T00:00:00Z --json
  Ok(Run(code: ran.status.exit_code()?, out: ran.stdout, err: ran.stderr))
}

proc effect_by_number(effects: List[Any], number: Int) -> Any {
  for effect in effects {
    if view.integer(view.member(effect, "number")) == number { return effect }
  }
  null
}

proc task_by_id(tasks: List[Any], identifier: Str) -> Any {
  for task in tasks {
    if view.text_member(task, "task_id") == identifier { return task }
  }
  null
}

proc restore_xd_store(backup: Path, target: Path) -> Result[Unit, Error] {
  if target.exists()? { return Err(TestError.Failed(f"refusing to overwrite {target.display()}")) }
  target.parent().mkdir(true)?
  let _ = fs.copy_file(backup, target, mode: 0o600)?
  let backup_state = fp"{backup}.xdstate"
  if backup_state.exists()? { let _ = fs.copy_file(backup_state, fp"{target}.xdstate", mode: 0o600)? }
  Ok(())
}

proc restore_xfx_sessions(from_v2: Path, to_v2: Path) -> Result[Unit, Error] {
  to_v2.mkdir(true)?
  let pattern = regex.compile("^[0-9a-f]{32}$")?
  for row in fs.children(from_v2)? {
    if row.kind != "dir" or !pattern.matches(row.name) { continue }
    let target = fp"{to_v2}/{row.name}"
    if target.exists()? { return Err(TestError.Failed(f"refusing to overwrite {target.display()}")) }
    let _ = fs.copy_tree(row.path, target)?
  }
  Ok(())
}

proc xd_backup_restore_preserves_state_and_classifies_doubt() -> Result[Unit, Error] {
  let source_home = fresh("xd04-source")?
  let target_home = fresh("xd04-restore")?
  let backup = fp"{source_home}/backup"
  backup.mkdir(true)?
  let free = "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1"
  let inflight = "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2"
  let referenced = "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3"
  let live = "d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4"
  let source_v2 = fp"{source_home}/.local/state/xfx/sessions/v2"
  for id in [free, inflight, referenced, live] {
    state_session(source_home, id)?
    fp"{source_v2}/{id}/checkpoint.json".write("checkpoint " + id + "\n")?
  }
  fp"{source_v2}/{inflight}/effect-1-k1.json".write(r"""{"turn":1,"key":"k1","operation":"provider.submit"}""" + "\n")?
  let old_ms = time.now() - 864000000
  age_tree_old(source_v2, old_ms)?
  let source_dir = fp"{source_home}/observation-fixtures"
  let env_words = xd_fakes(source_home, source_dir)?
  let state_text = r"""{"restored":0,"generation":4,"tasks":[{"task_id":"task-restored","kind":"xfx.turn","version":1,"phase":"sleeping","verdict":null,"wake_reason":null,"waiting":{"signals":["pre-backup-signal"],"children":[],"deadline":null,"parked":false},"recovery":{"attempts":1,"restarts":0,"generation":4,"fence":1},"revision":1,"checkpoint_digest":null,"live_input":null,"effects":[{"number":1,"key":"k1","operation":"provider.submit","state":"applied","note":null,"resolution":null,"payload":"{\"v\":1,\"session\":\"@REF@\"}","attempts":1,"result":null},{"number":2,"key":"k2","operation":"tool.shell","state":"unknown","note":"owner died before settle","resolution":null,"payload":"{\"v\":1,\"session\":\"@REF@\"}","attempts":1,"result":null},{"number":3,"key":"k3","operation":"provider.submit","state":"pending","note":null,"resolution":null,"payload":"{\"v\":1,\"session\":\"@REF@\"}","attempts":1,"result":null},{"number":4,"key":"k4","operation":"tool.read","state":"pending","note":null,"resolution":null,"payload":"{\"v\":1,\"session\":\"@REF@\"}","attempts":1,"result":null}]},{"task_id":"task-live","kind":"xfx.turn","version":1,"phase":"performing","verdict":null,"wake_reason":null,"waiting":{"signals":[],"children":[],"deadline":null,"parked":false},"recovery":{"attempts":1,"restarts":0,"generation":4,"fence":1},"revision":1,"checkpoint_digest":null,"live_input":"{\"v\":1,\"session\":\"@LIVE@\"}","effects":[]}]}""".replace("@REF@", with: referenced).replace("@LIVE@", with: live)
  let store = xd_store_state(source_home, state_text)?
  let template = load_fixture("xd-waiting-unknown-effect")?.replace("0718293a4b5c6d7e8f90a1b2c3d4e5f6", with: referenced)
  fp"{source_dir}/{referenced}.json".write(template)?

  let backup_v2 = fp"{backup}/xfx-sessions/v2"
  backup_v2.parent().mkdir(true)?
  let _ = fs.copy_tree(source_v2, backup_v2)?
  expect(([row.name for row in fs.children(backup_v2)? if row.kind == "dir"] |> sort) == ([free, inflight, referenced, live] |> sort), "xfx backup ids")?
  for id in [free, inflight, referenced, live] {
    expect(hash.sha256(fp"{backup_v2}/{id}/checkpoint.json")?.hex() == hash.sha256(fp"{source_v2}/{id}/checkpoint.json")?.hex(), "xfx backup digest " + id)?
  }
  expect(fp"{backup_v2}/{inflight}/effect-1-k1.json".exists()?, "xfx backup effect record")?

  let store_backup = fp"{backup}/xd-backup.sqlite"
  let store_before = store.read_text()?
  let state_store_before = fp"{store}.xdstate".read_text()?
  let backed = xd_command(source_home, env_words, ["backup", store.display(), store_backup.display()])?
  expect(backed.code == 0 and backed.out == "", f"xd backup: {backed.code} {backed.out} {backed.err}")?
  expect(store_backup.exists()?, "xd backup exists")?
  expect(fs.stat(store_backup)?.mode.bit_and(0o777) == 384, "xd backup mode 0600")?
  expect(store.read_text()? == store_before and fp"{store}.xdstate".read_text()? == state_store_before, "xd backup leaves source unchanged")?
  let backup_state = json.decode(fp"{store_backup}.xdstate".read_text()?)?
  expect(view.integer(view.member(backup_state, "restored")) == 1, "backup carries restored flag")?
  let again = xd_command(source_home, env_words, ["backup", store.display(), store_backup.display()])?
  expect(again.code == 1 and "exists" in again.err, f"backup overwrite: {again.code} {again.err}")?
  expect(store_backup.read_text()? == store_before, "existing backup untouched")?
  let mutated = state_store_before.replace("\"signals\":[\"pre-backup-signal\"]", with: "\"signals\":[\"pre-backup-signal\",\"after-backup-signal\"]")
  expect(mutated != state_store_before, "post-backup signal mutation applied")?
  fp"{store}.xdstate".write(mutated)?

  let target_store = fp"{target_home}/.local/state/xd/interactive.sqlite"
  target_store.parent().mkdir(true)?
  target_store.write("existing canonical store\n")?
  match restore_xd_store(store_backup, target_store) {
    Ok(_) => expect(false, "restore overwrote an existing canonical store")?
    Err(error) => expect("refusing to overwrite" in error.message, "restore refusal: " + error.message)?
  }
  expect(target_store.read_text()? == "existing canonical store\n" and store_backup.exists()?, "restore refusal leaves both intact")?
  target_store.remove()?
  restore_xd_store(store_backup, target_store)?
  let path_run = xd_command(target_home, env_words, ["path", "interactive"])?
  expect(path_run.code == 0 and path_run.out.trim() == target_store.display(), f"xd path: {path_run.code} {path_run.out} {path_run.err}")?
  let check_run = xd_command(target_home, env_words, ["check", target_store.display()])?
  expect(check_run.code == 0, "xd check restored store")?
  let unresolved = xd_command(target_home, env_words, ["unresolved", target_store.display()])?
  expect(unresolved.code == 0, f"xd unresolved: {unresolved.code} {unresolved.err}")?
  let rows = [line for line in unresolved.out.trim().split("\n") if line != ""]
  expect(rows.len() == 1, "xd unresolved restored rows: " + unresolved.out)?
  let row = json.decode(rows[0])?
  expect(view.text_member(row, "task") == "task-restored" and view.integer(view.member(row, "number")) == 2 and
         view.text_member(row, "state") == "unknown" and view.text_member(row, "note") == "owner died before settle", "restored unknown row")?
  expect(referenced in (view.string(view.member(row, "payload")) ?? ""), "restored payload references session")?
  let restored = json.decode(fp"{target_store}.xdstate".read_text()?)?
  expect(view.integer(view.member(restored, "restored")) == 2, "restored flag opened")?
  let generation = view.integer(view.member(restored, "generation")) ?? 0
  expect(generation > 4 and generation > 1000000000000, "generation bumped: " + f"{generation}")?
  let restored_task = task_by_id(view.elements(view.member(restored, "tasks")), "task-restored")
  let restored_states = [view.text_member(item, "state") ?? "" for item in view.elements(view.member(restored_task, "effects"))]
  expect(restored_states == ["applied", "unknown", "doubt", "doubt"], "restored effect states " + restored_states.join(separator: ","))?
  let signals = [view.string(item) ?? "" for item in view.elements(view.member(view.member(restored_task, "waiting"), "signals"))]
  expect(signals == ["pre-backup-signal"], "post-backup signals stay out of the copy: " + signals.join(separator: ","))?
  expect(view.integer(view.member(view.member(restored_task, "recovery"), "generation")) == generation, "task generation bumped")?
  let source_after = json.decode(fp"{store}.xdstate".read_text()?)?
  let source_task = task_by_id(view.elements(view.member(source_after, "tasks")), "task-restored")
  let source_states = [view.text_member(item, "state") ?? "" for item in view.elements(view.member(source_task, "effects"))]
  expect(view.integer(view.member(source_after, "restored")) == 0 and source_states == ["applied", "unknown", "pending", "pending"], "source store untouched by restore")?
  let viewed = tool(target_home, ["inspect", "xd", "task-restored", "--json"], overlay: env_words)?
  expect(viewed.code == 0, f"inspect xd restored: {viewed.code} {viewed.err}")?
  let viewed_task = view.member(json.decode(viewed.out)?, "task")
  let viewed_states = [view.text_member(item, "state") ?? "" for item in view.elements(view.member(viewed_task, "effects"))]
  expect(viewed_states == ["applied", "unknown", "doubt", "doubt"], "inspect xd restored states " + viewed_states.join(separator: ","))?

  let target_v2 = fp"{target_home}/.local/state/xfx/sessions/v2"
  let conflict = fp"{target_home}/xfx-conflict"
  fp"{conflict}/{inflight}".mkdir(true)?
  fp"{conflict}/{inflight}/sentinel.txt".write("keep\n")?
  match restore_xfx_sessions(backup_v2, conflict) {
    Ok(_) => expect(false, "restore overwrote an existing canonical session")?
    Err(error) => expect("refusing to overwrite" in error.message, "xfx restore refusal: " + error.message)?
  }
  expect(fp"{conflict}/{inflight}/sentinel.txt".read_text()? == "keep\n", "existing xfx session untouched")?
  restore_xfx_sessions(backup_v2, target_v2)?
  expect(([row.name for row in fs.children(target_v2)? if row.kind == "dir"] |> sort) == ([free, inflight, referenced, live] |> sort), "restored xfx ids")?
  for id in [free, inflight, referenced, live] {
    expect(hash.sha256(fp"{target_v2}/{id}/checkpoint.json")?.hex() == hash.sha256(fp"{backup_v2}/{id}/checkpoint.json")?.hex(), "restored digest " + id)?
  }
  expect(fp"{target_v2}/{inflight}/effect-1-k1.json".exists()?, "restored in-flight effect record")?
  age_tree_old(target_v2, old_ms)?

  let observed = tool(target_home, ["inspect", "xfx", referenced, "--json"], overlay: env_words)?
  expect(observed.code == 0, f"inspect xfx restored: {observed.code} {observed.err}")?
  let observed_task = task_by_id(view.elements(view.member(json.decode(observed.out)?, "xd")), "task-restored")
  let observed_states = [view.text_member(item, "state") ?? "" for item in view.elements(view.member(observed_task, "effects"))]
  expect(observed_states == ["applied", "unknown", "doubt", "doubt"], "xfx reader restored states " + observed_states.join(separator: ","))?

  let cleanup = cleanup_home(target_home, env_words)?
  expect(cleanup.code == 0, f"cleanup-sessions: {cleanup.code} {cleanup.err}")?
  let cleanup_report = json.decode(cleanup.out)?
  var xfx_removed = -1
  var xfx_retained = -1
  var xfx_errors = -1
  var xfx_notes: List[Str] = []
  for row in view.elements(view.member(cleanup_report, "harnesses")) {
    if view.text_member(row, "harness") == "xfx" {
      xfx_removed = view.integer(view.member(row, "removed")) ?? -1
      xfx_retained = view.integer(view.member(row, "retained")) ?? -1
      xfx_errors = view.elements(view.member(row, "errors")).len()
      xfx_notes = [view.string(item) ?? "" for item in view.elements(view.member(row, "notes"))]
    }
  }
  expect(xfx_removed == 1 and xfx_retained == 3 and xfx_errors == 0, f"cleanup counts: {cleanup.out} {cleanup.err}")?
  expect([note for note in xfx_notes if "in-flight effect record" in note].len() == 1, "cleanup effect note: " + xfx_notes.join(separator: "; "))?
  expect([note for note in xfx_notes if "referenced by a live or unresolved xd task" in note].len() == 2, "cleanup xd notes: " + xfx_notes.join(separator: "; "))?
  expect(!(fp"{target_v2}/{free}".exists()?), "unreferenced expired session removed")?
  for id in [inflight, referenced, live] {
    expect(fp"{target_v2}/{id}".exists()?, "retained restored session " + id)?
    expect(hash.sha256(fp"{target_v2}/{id}/checkpoint.json")?.hex() == hash.sha256(fp"{backup_v2}/{id}/checkpoint.json")?.hex(), "retained digest " + id)?
  }
  expect(store_backup.exists()?, "backup stays intact")?
  Ok()
}

proc xd_unresolved_effects_stay_in_cost_and_resolve_audited() -> Result[Unit, Error] {
  let home = fresh("xd-unresolved")?
  let source_dir = fp"{home}/observation-fixtures"
  let env_words = xd_fakes(home, source_dir)?
  let id = "0718293a4b5c6d7e8f90a1b2c3d4e5f6"
  install_fixture(home, id, "xd-waiting-unknown-effect")?
  state_session(home, id)?
  let state_text = r"""{"restored":0,"generation":4,"tasks":[{"task_id":"task-wait-1","kind":"xfx.turn","version":1,"phase":"sleeping","verdict":null,"wake_reason":null,"waiting":{"signals":["permit-abc"],"children":[],"deadline":null,"parked":true},"recovery":{"attempts":2,"restarts":1,"generation":4,"fence":7},"revision":3,"checkpoint_digest":null,"live_input":null,"effects":[{"number":1,"key":"k1","operation":"provider.submit","state":"applied","note":null,"resolution":null,"payload":"{\"v\":1,\"session\":\"@ID@\"}","attempts":1,"result":null},{"number":2,"key":"k2","operation":"tool.shell","state":"unknown","note":"owner died before settle","resolution":null,"payload":"{\"v\":1,\"session\":\"@ID@\"}","attempts":1,"result":null},{"number":3,"key":"k3","operation":"provider.submit","state":"doubt","note":"restored store","resolution":null,"payload":"{\"v\":1,\"session\":\"@ID@\"}","attempts":1,"result":null},{"number":4,"key":"k4","operation":"tool.read","state":"resolved","note":"reconciled","resolution":"not_applied","payload":"{\"v\":1,\"session\":\"@ID@\"}","attempts":1,"result":null}]},{"task_id":"task-retry-2","kind":"xfx.turn","version":1,"phase":"performing","verdict":null,"wake_reason":null,"waiting":{"signals":[],"children":[],"deadline":null,"parked":false},"recovery":{"attempts":1,"restarts":0,"generation":4,"fence":1},"revision":1,"checkpoint_digest":null,"live_input":null,"effects":[{"number":1,"key":"k6","operation":"provider.submit","state":"unknown","note":"operator retry","resolution":null,"payload":"{\"v\":1,\"session\":\"@ID@\"}","attempts":1,"result":null}]},{"task_id":"task-reject-3","kind":"xfx.turn","version":1,"phase":"performing","verdict":null,"wake_reason":null,"waiting":{"signals":[],"children":[],"deadline":null,"parked":false},"recovery":{"attempts":1,"restarts":0,"generation":4,"fence":1},"revision":1,"checkpoint_digest":null,"live_input":null,"effects":[{"number":1,"key":"k7","operation":"tool.write","state":"unknown","note":"operator check","resolution":null,"payload":"{\"v\":1,\"session\":\"@ID@\"}","attempts":1,"result":null}]},{"task_id":"task-bound-4","kind":"xfx.turn","version":1,"phase":"performing","verdict":null,"wake_reason":null,"waiting":{"signals":[],"children":[],"deadline":null,"parked":false},"recovery":{"attempts":1,"restarts":0,"generation":4,"fence":1},"revision":1,"checkpoint_digest":null,"live_input":null,"effects":[{"number":1,"key":"k8","operation":"tool.write","state":"unknown","note":"attempt bound","resolution":null,"payload":"{\"v\":1,\"session\":\"@ID@\"}","attempts":100,"result":null}]}]}""".replace("@ID@", with: id)
  let store = xd_store_state(home, state_text)?
  let state_before = fp"{store}.xdstate".read_text()?
  let store_before = store.read_text()?
  let window = ["--since", "2026-12-26T14:00:00Z", "--until", "2026-12-26T16:00:00Z"]

  let viewed = tool(home, ["inspect", "xd", "task-wait-1", "--json"], overlay: env_words)?
  expect(viewed.code == 0, f"inspect xd: {viewed.code} {viewed.err}")?
  let task = view.member(json.decode(viewed.out)?, "task")
  let states = [view.text_member(item, "state") ?? "" for item in view.elements(view.member(task, "effects"))]
  expect(states == ["applied", "unknown", "doubt", "resolved"], "inspect xd states " + states.join(separator: ","))?
  expect(fp"{store}.xdstate".read_text()? == state_before and store.read_text()? == store_before, "inspect xd is read-only")?

  let cost_run = tool(home, ["cost", "xfx", @window, "--json"], overlay: env_words)?
  expect(cost_run.code == 0, f"cost xfx: {cost_run.code} {cost_run.err}")?
  let report = json.decode(cost_run.out)?
  let unresolved = view.elements(view.member(report, "unresolved_effects"))
  expect(unresolved.len() == 5, "unresolved effects: " + cost_run.out)?
  let keys = [view.text_member(item, "key") ?? "" for item in unresolved]
  expect(keys == ["k2", "k3", "k6", "k7", "k8"], "unresolved keys " + keys.join(separator: ","))?
  let states_seen = [view.text_member(item, "state") ?? "" for item in unresolved]
  expect(states_seen == ["unknown", "doubt", "unknown", "unknown", "unknown"], "unresolved states " + states_seen.join(separator: ","))?
  expect(view.text_member(unresolved[0], "session") == id and view.text_member(unresolved[0], "note") == "owner died before settle" and
         view.member(unresolved[0], "resolution") == null, "unknown effect fields")?
  expect(view.text_member(unresolved[1], "note") == "restored store", "doubt effect note")?
  let models = view.elements(view.member(report, "models"))
  expect(models.len() == 1 and view.integer(view.member(view.member(models[0], "totals"), "calls")) == 1 and
         view.integer(view.member(view.member(models[0], "totals"), "input_tokens")) == 210, "cost tokens unchanged: " + cost_run.out)?
  let shown = tool(home, ["cost", "xfx", @window], overlay: env_words)?
  expect(shown.code == 0 and "5 unresolved xd effects in doubt or unknown; resolve with xd.xsh resolve:" in shown.out and
         "task-wait-1 k2 tool.shell: unknown (owner died before settle)" in shown.out and
         "task-wait-1 k3 provider.submit: doubt (restored store)" in shown.out and
         "task-retry-2 k6 provider.submit: unknown (operator retry)" in shown.out, f"cost text: {shown.out} {shown.err}")?
  let outside = tool(home, ["cost", "xfx", "--since", "2027-01-01T00:00:00Z", "--json"], overlay: env_words)?
  expect(outside.code == 0, f"outside window cost: {outside.code} {outside.err}")?
  let outside_report = json.decode(outside.out)?
  expect(view.elements(view.member(outside_report, "unresolved_effects")).len() == 5 and
         view.elements(view.member(outside_report, "models")).is_empty(), "unresolved effects stay outside the window")?
  let outside_text = tool(home, ["cost", "xfx", "--since", "2027-01-01T00:00:00Z"], overlay: env_words)?
  expect(outside_text.code == 0 and "5 unresolved xd effects" in outside_text.out and !("no model requests in this window" in outside_text.out),
         f"outside window text: {outside_text.out} {outside_text.err}")?
  expect(fp"{store}.xdstate".read_text()? == state_before and store.read_text()? == store_before, "cost is read-only")?

  let unresolved_run = xd_command(home, env_words, ["unresolved", store.display()])?
  expect(unresolved_run.code == 0, f"xd unresolved: {unresolved_run.code} {unresolved_run.err}")?
  let rows = [line for line in unresolved_run.out.trim().split("\n") if line != ""]
  expect(rows.len() == 4, "xd unresolved rows: " + unresolved_run.out)?
  let labels = [f"{view.text_member(json.decode(row)?, "task") ?? ""}:{view.integer(view.member(json.decode(row)?, "number")) ?? 0}" for row in rows]
  expect(labels == ["task-wait-1:2", "task-retry-2:1", "task-reject-3:1", "task-bound-4:1"], "unresolved tasks " + labels.join(separator: ","))?
  expect(view.string(view.member(json.decode(rows[0])?, "payload")) == r"""{"v":1,"session":"@ID@"}""".replace("@ID@", with: id), "unresolved payload")?

  let doubt_refused = xd_command(home, env_words, ["resolve", store.display(), "task-wait-1", "3", "applied", "{}"])?
  expect(doubt_refused.code == 1 and "doubt" in doubt_refused.err, f"doubt resolve: {doubt_refused.code} {doubt_refused.err}")?
  let applied = xd_command(home, env_words, ["resolve", store.display(), "task-wait-1", "2", "applied", r"""{"effect":"settled","value":42}"""])?
  expect(applied.code == 0 and applied.out == "", f"applied resolve: {applied.code} {applied.out} {applied.err}")?
  let applied_show = json.decode(xd_command(home, env_words, ["show", store.display(), "task-wait-1"])?.out)?
  let applied_effect = effect_by_number(view.elements(view.member(applied_show, "effects")), 2)
  expect(view.text_member(applied_effect, "state") == "applied" and view.text_member(applied_effect, "resolution") == "applied" and
         view.text_member(applied_effect, "note") == "owner died before settle", "applied audit state")?
  let applied_result = view.member(applied_effect, "result")
  expect(view.integer(view.member(applied_result, "value")) == 42 and view.text_member(applied_result, "effect") == "settled", "applied audit result")?
  let after_applied = json.decode(tool(home, ["cost", "xfx", @window, "--json"], overlay: env_words)?.out)?
  let after_applied_keys = [view.text_member(item, "key") ?? "" for item in view.elements(view.member(after_applied, "unresolved_effects"))]
  expect(after_applied_keys == ["k3", "k6", "k7", "k8"], "resolved effect leaves cost: " + after_applied_keys.join(separator: ","))?
  let already = xd_command(home, env_words, ["resolve", store.display(), "task-wait-1", "1", "applied", "{}"])?
  expect(already.code == 1 and "only unknown effects resolve" in already.err, f"non-unknown resolve: {already.code} {already.err}")?
  let rejected = xd_command(home, env_words, ["resolve", store.display(), "task-reject-3", "1", "rejected", "operator rejected"])?
  expect(rejected.code == 0, f"rejected resolve: {rejected.code} {rejected.err}")?
  let rejected_show = json.decode(xd_command(home, env_words, ["show", store.display(), "task-reject-3"])?.out)?
  let rejected_effect = view.elements(view.member(rejected_show, "effects"))[0]
  expect(view.text_member(rejected_effect, "state") == "rejected" and view.text_member(rejected_effect, "note") == "operator rejected" and
         view.text_member(rejected_effect, "resolution") == "rejected", "rejected audit")?
  let retried = xd_command(home, env_words, ["resolve", store.display(), "task-retry-2", "1", "not-applied", "operator says retry"])?
  expect(retried.code == 0, f"not-applied resolve: {retried.code} {retried.err}")?
  let retried_show = json.decode(xd_command(home, env_words, ["show", store.display(), "task-retry-2"])?.out)?
  let retried_effect = view.elements(view.member(retried_show, "effects"))[0]
  expect(view.text_member(retried_effect, "state") == "pending" and view.integer(view.member(retried_effect, "attempts")) == 2 and
         view.text_member(retried_effect, "resolution") == "not_applied" and view.text_member(retried_effect, "note") == "operator says retry",
         "not-applied audit")?
  let again_retry = xd_command(home, env_words, ["resolve", store.display(), "task-retry-2", "1", "not-applied", "again"])?
  expect(again_retry.code == 1 and "only unknown effects resolve" in again_retry.err, f"retry after not-applied: {again_retry.code} {again_retry.err}")?
  let bound = xd_command(home, env_words, ["resolve", store.display(), "task-bound-4", "1", "not-applied", "retry"])?
  expect(bound.code == 1 and "100 attempt bound" in bound.err, f"bounded retry: {bound.code} {bound.err}")?
  let bound_show = json.decode(xd_command(home, env_words, ["show", store.display(), "task-bound-4"])?.out)?
  let bound_effect = view.elements(view.member(bound_show, "effects"))[0]
  expect(view.text_member(bound_effect, "state") == "unknown" and view.integer(view.member(bound_effect, "attempts")) == 100, "bound state unchanged")?
  let settled = xd_command(home, env_words, ["resolve", store.display(), "task-bound-4", "1", "applied", "{}"])?
  expect(settled.code == 0, f"bound applied: {settled.code} {settled.err}")?
  let final_cost = json.decode(tool(home, ["cost", "xfx", @window, "--json"], overlay: env_words)?.out)?
  let final_keys = [view.text_member(item, "key") ?? "" for item in view.elements(view.member(final_cost, "unresolved_effects"))]
  expect(final_keys == ["k3"], "only unresolved doubt remains: " + final_keys.join(separator: ","))?
  let final_unresolved = xd_command(home, env_words, ["unresolved", store.display()])?
  expect(final_unresolved.code == 0 and final_unresolved.out.trim() == "", "xd unresolved empty after resolves: " + final_unresolved.out)?
  let after_state = fp"{store}.xdstate".read_text()?
  let _ = tool(home, ["inspect", "xd", "task-wait-1", "--json"], overlay: env_words)?
  let _ = tool(home, ["cost", "xfx", @window, "--json"], overlay: env_words)?
  expect(fp"{store}.xdstate".read_text()? == after_state and store.read_text()? == store_before, "usr audit remains read-only after resolves")?
  Ok()
}

proc fx_tree(location: Path) -> Result[List[Str], Error] {
  var rows: List[Str] = []
  for entry in fs.walk(location, gitignore: false, hidden: true)? {
    if entry.kind == "dir" { continue }
    let relative = entry.path.relative_to(location).display()
    rows = rows.push(f"{relative}={entry.path.read_text()?}")
  }
  Ok(rows |> sort())
}

proc fx_evidence_stays_readable_after_xfx_adoption_and_removal() -> Result[Unit, Error] {
  let home = fresh("fx-audit")?
  let repo = fresh("fx-audit-repo")?
  let dir = repo.display()
  let legacy_id = "legacyfx"
  let legacy_dir = fp"{home}/.fx/sessions/v2/{legacy_id}"
  let blob_name = "result-abcdef0123456789.txt"
  let blob = fp"{legacy_dir}/blobs/abcdef0123456789"
  blob.parent().mkdir(true)?
  blob.write("full pre-adoption result")?
  jsonl(fp"{legacy_dir}/log.jsonl", [
    f"""{{"v":1,"seq":1,"ts":1797536115571,"kind":"session_created","id":"{legacy_id}","workspace":"{dir}","role":"root","host":"app"}}""",
    r"""{"v":1,"seq":2,"ts":1797536115571,"kind":"turn_started","turn":1}""",
    r"""{"v":1,"seq":3,"ts":1797536115571,"kind":"item","turn":1,"type":"user","data":{"text":"Before adoption"}}""",
    r"""{"v":1,"seq":4,"ts":1797536115572,"kind":"item","turn":1,"type":"assistant","data":{"text":"Pre-adoption answer"}}""",
    r"""{"v":1,"seq":5,"ts":1797536115574,"kind":"item","turn":1,"type":"tool_call","data":{"call_id":"c1","tool_name":"shell","arguments_json":"{\"command\":\"ls\"}"}}""",
    f"""{{"v":1,"seq":6,"ts":1797536115575,"kind":"item","turn":1,"type":"tool_result","data":{{"call_id":"c1","tool_name":"shell","status":"success","artifact_ref":"{blob_name}","preview":"[preview]"}}}}""",
    r"""{"v":1,"seq":7,"ts":1797536115576,"kind":"turn_committed","turn":1}"""
  ])?
  let before = fx_tree(fp"{home}/.fx")?

  let env_words = fake_stores(home)?
  let xfx_id = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
  let xfx_doc = load_fixture("code-mode")?.replace("f60718293a4b5c6d7e8f90a1b2c3d4e5", with: xfx_id).replace("/repo", with: dir)
  install_document(home, xfx_id, xfx_doc)?
  state_session(home, xfx_id)?
  let adopted = xfx_tool(home, env_words, ["inspect", "xfx", xfx_id, "--json"])?
  expect(adopted.code == 0, f"xfx inspect after adoption: {adopted.code} {adopted.err}")?
  let adopted_handoff = xfx_tool(home, env_words, ["handoff", "xfx", xfx_id])?
  expect(adopted_handoff.code == 0, f"xfx handoff after adoption: {adopted_handoff.code} {adopted_handoff.err}")?
  expect(fx_tree(fp"{home}/.fx")? == before, "XFX adoption changed ~/.fx")?

  let base_path = (run.capture --text env PATH="/usr/bin:/bin" sh -c "command -v fx")?
  expect(base_path.status.exit_code()? != 0, "fx is unexpectedly present on the base PATH")?
  let no_fx: Map[Str] = {PATH: "/usr/bin:/bin"}
  let inspected = tool(home, ["inspect", "fx", legacy_id, "--json"], overlay: no_fx)?
  expect(inspected.code == 0, f"fx inspect after removal: {inspected.code} {inspected.err}")?
  let found = json.decode(inspected.out)?
  let session = view.member(found, "session")
  let events = events_of(found)
  expect(view.text_member(session, "workspace") == dir and view.text_member(session, "id") == legacy_id, "fx audit session header")?
  expect(kinds(found).join(separator: ",") == "message,message,tool_call,tool_result", "fx audit event kinds: " + kinds(found).join(separator: ","))?
  expect(view.text_member(events[3], "text") == "full pre-adoption result", "fx audit blob result missing")?
  let handoff = tool(home, ["handoff", "fx", legacy_id], overlay: no_fx)?
  expect(handoff.code == 0 and "# Session handoff: fx legacyfx" in handoff.out and "full pre-adoption result" in handoff.out,
         f"fx audit handoff: {handoff.code} {handoff.err}")?
  let latest = tool(home, ["inspect", "fx", "latest", "--dir", dir, "--json"], overlay: no_fx)?
  expect(latest.code == 0 and view.text_member(view.member(json.decode(latest.out)?, "session"), "id") == legacy_id,
         f"fx audit latest: {latest.code} {latest.err}")?
  expect(fx_tree(fp"{home}/.fx")? == before, "reading ~/.fx changed it")?

  let stub_bin = fp"{home}/fx-stub"
  stub_bin.mkdir(true)?
  let marker = fp"{home}/fx-invoked"
  write_script(fp"{stub_bin}/fx", f"#!/bin/sh\nprintf invoked >> '{marker}'\nexit 99\n")?
  let stub_path = f"{stub_bin.display()}:/usr/bin:/bin"
  let stub_overlay: Map[Str] = {PATH: stub_path}
  let stub_inspect = tool(home, ["inspect", "fx", legacy_id], overlay: stub_overlay)?
  expect(stub_inspect.code == 0, f"fx inspect with failing fx stub: {stub_inspect.code} {stub_inspect.err}")?
  let stub_handoff = tool(home, ["handoff", "fx", legacy_id], overlay: stub_overlay)?
  expect(stub_handoff.code == 0, f"fx handoff with failing fx stub: {stub_handoff.code} {stub_handoff.err}")?
  expect(!(marker.exists() ?? false), "the fx binary was invoked for a read-only audit")?

  let cleanup_launcher = fp"{source}/dotfiles/base/.local/bin/cleanup-sessions"
  let cleanup_extra = [f"PATH={stub_path}"]
  let cleaned = (run.capture --text env @UNSET HOME=$home USR_ADMISSION=off SYNC_XSH_CACHE=$session_xsh_cache() @cleanup_extra sh $cleanup_launcher --json)?
  expect(cleaned.status.exit_code()? == 0, f"cleanup-sessions failed: {cleaned.status.exit_code()?} {cleaned.stderr}")?
  expect(fx_tree(fp"{home}/.fx")? == before, "cleanup-sessions changed ~/.fx")?
  let reread = tool(home, ["inspect", "fx", legacy_id, "--json"], overlay: stub_overlay)?
  expect(reread.code == 0, f"fx inspect after cleanup: {reread.code} {reread.err}")?
  Ok()
}

proc codex_history_stays_readable_read_only() -> Result[Unit, Error] {
  let home = fresh("codex-audit")?
  let repo = fresh("codex-audit-repo")?
  let dir = repo.display()
  let log = fp"{home}/.codex/sessions/2026/12/20/rollout-2026-12-20T17-00-00-codex-audit.jsonl"
  jsonl(log, [
    f"""{{"timestamp":"2026-12-20T17:00:00Z","ordinal":0,"type":"session_meta","payload":{{"id":"codex-audit","session_id":"codex-audit","cwd":"{dir}","parent_thread_id":null}}}}""",
    r"""{"timestamp":"2026-12-20T17:00:01Z","ordinal":1,"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Fix it. token=ghp_abcdefghijklmnop"}]}}""",
    r"""{"timestamp":"2026-12-20T17:00:02Z","ordinal":2,"type":"response_item","payload":{"type":"function_call","name":"exec","call_id":"c1","arguments":"{\"cmd\":\"ls\"}"}}""",
    r"""{"timestamp":"2026-12-20T17:00:03Z","ordinal":3,"type":"response_item","payload":{"type":"function_call_output","call_id":"c1","output":"ok"}}""",
    r"""{"timestamp":"2026-12-20T17:00:04Z","ordinal":4,"type":"turn_context","payload":{"model":"gpt-6.1-terra"}}""",
    r"""{"timestamp":"2026-12-20T17:00:05Z","ordinal":5,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":12,"cached_input_tokens":4,"cache_write_input_tokens":0,"output_tokens":3,"reasoning_output_tokens":1}}}}"""
  ])?
  let before = log.read_text()?
  let found = inspect(home, "codex", "codex-audit")?
  expect(view.text_member(view.member(found, "session"), "workspace") == dir, "codex audit workspace")?
  let latest = tool(home, ["inspect", "codex", "latest", "--dir", dir, "--json"])?
  expect(latest.code == 0 and view.text_member(view.member(json.decode(latest.out)?, "session"), "id") == "codex-audit",
         f"codex audit latest: {latest.code} {latest.err}")?
  let draft = tool(home, ["handoff", "codex", "codex-audit"])?
  expect(draft.code == 0 and "# Session handoff: codex codex-audit" in draft.out and
         "- Workspace: `" + dir + "`" in draft.out and "token=[redacted]" in draft.out and
         !("ghp_abcdefghijklmnop" in draft.out) and "- `exec`: " in draft.out and "- reported: ok" in draft.out,
         f"codex handoff: {draft.code} {draft.err} {draft.out}")?
  let window = ["--since", "2026-12-20T16:54:58Z", "--until", "2026-12-20T18:00:00Z"]
  let scanned = tool(home, ["scan", "codex", @window, ".type"])?
  expect(scanned.code == 0 and scanned.out == "session_meta\nresponse_item\nresponse_item\nresponse_item\nturn_context\nevent_msg\n",
         f"codex scan: {scanned.code} {scanned.out} {scanned.err}")?
  expect("read 1 transcripts" in scanned.err, "codex scan count: " + scanned.err)?
  let cost = tool(home, ["cost", "codex", @window])?
  expect(cost.code == 0 and "gpt-6.1-terra: calls 1" in cost.out, f"codex audit cost: {cost.code} {cost.out} {cost.err}")?
  expect(log.read_text()? == before, "legacy Codex history changed")?
  Ok()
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
  report("scan filters records in the window", scan_filters_records_in_the_window()),
  report("cost counts each call once and weights it", cost_counts_each_call_once_and_weights_it()),
  report("only a store-wide read enters the host budget", only_a_store_wide_read_enters_the_host_budget()),
  report("claude records ordered events and lineage", claude_records_ordered_events_and_lineage()),
  report("json layout keeps the established order and ascii", json_layout_keeps_the_established_order_and_ascii()),
  report("code mode inner calls are marked as script calls", code_mode_inner_calls_are_marked_as_script_calls()),
  report("real code mode transcript with interrupted and completed scripts", real_code_mode_transcript_with_interrupted_and_completed_scripts()),
  report("codex records tool calls and extent", codex_records_tool_calls_and_extent()),
  report("codex keeps times and compactions", codex_keeps_times_and_compactions()),
  report("pi records tool parts", pi_records_tool_parts()),
  report("opencode reads sqlite messages and parent", opencode_reads_sqlite_messages_and_parent()),
  report("devin uses transcript and database metadata", devin_uses_transcript_and_database_metadata()),
  report("devin database follows the main chain", devin_database_follows_the_main_chain()),
  report("antigravity reads transcript and subagent registry", antigravity_reads_transcript_and_subagent_registry()),
  report("fx records committed turns and full blob results", fx_records_committed_turns_and_full_blob_results()),
  report("fx child lineage and latest", fx_child_lineage_and_latest()),
  report("trailing blank lines do not hide a malformed final record", trailing_blank_lines_do_not_hide_a_malformed_final_record()),
  report("missing mismatched and invalid ids fail explicitly", missing_mismatched_and_invalid_ids_fail_explicitly()),
  report("latest resolves by recorded workspace and timestamps", latest_resolves_by_recorded_workspace_and_timestamps()),
  report("latest reads past records without a directory and long lines", latest_reads_past_records_without_a_directory_and_long_lines()),
  report("handoff goal leaves out what claude wrote itself", handoff_goal_leaves_out_what_claude_wrote_itself()),
  report("latest fails on tied activity and uses mtime when no timestamps", latest_fails_on_tied_activity_and_uses_mtime_when_no_timestamps()),
  report("latest resolves opencode and excludes child sessions", latest_resolves_opencode_and_excludes_child_sessions()),
  report("latest resolves codex pi and devin", latest_resolves_codex_pi_and_devin()),
  report("malformed database fails without a traceback", malformed_database_fails_without_a_traceback()),
  report("handoff redacts and writes a private new file", handoff_redacts_and_writes_a_private_new_file()),
  report("help and version carry the owned footer", help_and_version_carry_the_owned_footer()),
  report("xfx fixtures validate and normalize", xfx_fixtures_validate_and_normalize()),
  report("xfx errors and version mismatch", xfx_errors_and_version_mismatch()),
  report("xfx seconds fallback and missing store", xfx_seconds_fallback_and_missing_store()),
  report("xfx latest, handoff and state home", xfx_latest_handoff_and_state_home()),
  report("xfx cost counts each request once and separately", xfx_cost_counts_each_request_once_and_separately()),
  report("xfx scan reads structured documents", xfx_scan_reads_structured_documents()),
  report("xd task view reads observe jsonl", xd_task_view_reads_observe_jsonl()),
  report("xfx readers preserve legacy history", xfx_readers_preserve_legacy_history()),
  report("fx evidence stays readable after adoption and removal", fx_evidence_stays_readable_after_xfx_adoption_and_removal()),
  report("pi exact latest and handoff fixture", pi_exact_latest_and_handoff_fixture()),
  report("pi scan and cost keep audit coverage", pi_scan_and_cost_keep_audit_coverage()),
  report("cost rejects invalid UTF-8", cost_rejects_invalid_utf8()),
  report("codex cost counts each token_count event once", codex_cost_counts_each_token_count_once()),
  report("codex history stays readable read-only", codex_history_stays_readable_read_only()),
  report("xd backup restore preserves state and classifies doubt", xd_backup_restore_preserves_state_and_classifies_doubt()),
  report("xd unresolved effects stay in cost and resolve audited", xd_unresolved_effects_stay_in_cost_and_resolve_audited())
]
let failed = [passed for passed in results if !passed]
exit 1 unless failed.is_empty()
