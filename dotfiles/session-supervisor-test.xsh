use xsh_test

type World = {root: Path, home: Path, bin: Path, work: Path, wd: Str}
type Prompt = {master: Int, pid: Int, text: Str}

const GOAL_PREFIX = "plugin:006f00700065006e0063006f00640065002e0067006f0061006c:session:"
const IDLE = "CASCADE_RUN_STATUS_IDLE"
const RUNNING = "CASCADE_RUN_STATUS_RUNNING"

let source = p".".resolve()?
let tool = fp"{source}/dotfiles/base/.local/bin/session-supervisor"
let xsh = applet.current_exe()?
let tmux_script = r"""#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_ROOT/tmux.log"
if [ -e "$FAKE_ROOT/block" ]; then
  want=$(cat "$FAKE_ROOT/block")
  if [ "$1" = "$want" ] || [ "$4" = "$want" ]; then
    : > "$FAKE_ROOT/blocked"
    exec sleep 30
  fi
fi
case "$1" in
list-panes) cat "$FAKE_ROOT/panes" ;;
send-keys)
  if [ "$4" = -l ] && [ -e "$FAKE_ROOT/fail-literal" ]; then
    echo "send failed" >&2
    exit 1
  fi
  if [ "$4" = -l ] && [ "$5" = "/goal resume" ] && [ -e "$FAKE_ROOT/flip.xsh" ]; then
    "$FAKE_XSH" "$FAKE_ROOT/flip.xsh"
  fi
  ;;
esac
"""
let pgrep_script = r"""#!/bin/sh
cat "$FAKE_ROOT/pgrep.$2" 2>/dev/null
exit 0
"""
let ps_script = r"""#!/bin/sh
name=$(printf '%s' "$2" | tr -d =)
cat "$FAKE_ROOT/ps.$name.$4" 2>/dev/null
exit 0
"""

pure lit(text: Str) -> Str {
  "'" + text.replace("'", with: "''") + "'"
}

proc sql(file: Path, statements: List[Str]) -> Result[Unit, Error] {
  file.parent().mkdir(true)?
  with db = sqlite.open(file)? {
    for statement in statements {
      let _ = db.execute(statement)?
    }
  }
}

proc world(base: Path, label: Str) -> Result[World, Error] {
  let root = fp"{base}/{label}"
  let home = fp"{root}/home"
  let bin = fp"{root}/bin"
  let work = fp"{root}/work"
  work.mkdir(true)?
  bin.mkdir(true)?
  home.mkdir(true)?
  xsh_test.write_exec(fp"{bin}/tmux", tmux_script)?
  xsh_test.write_exec(fp"{bin}/pgrep", pgrep_script)?
  xsh_test.write_exec(fp"{bin}/ps", ps_script)?
  fp"{root}/panes".write("")?
  Ok(World(root: root, home: home, bin: bin, work: work, wd: work.resolve()?.display()))
}

proc environment(w: World) -> Result[Map[Bytes], Error] {
  var table: Map[Bytes] = {}
  table["HOME"] = bytes.from_text(w.home.display())
  table["PATH"] = bytes.from_text(f"{w.bin}:{env.get("PATH")?}")
  table["FAKE_ROOT"] = bytes.from_text(w.root.display())
  table["FAKE_XSH"] = bytes.from_text(xsh.display())
  Ok(table)
}

proc overlay(w: World) -> Result[Map[Str], Error] {
  var table: Map[Str] = {}
  table["HOME"] = w.home.display()
  table["PATH"] = f"{w.bin}:{env.get("PATH")?}"
  table["FAKE_ROOT"] = w.root.display()
  table["FAKE_XSH"] = xsh.display()
  Ok(table)
}

proc append(file: Path, line: Str) -> Result[Unit, Error] {
  let before = if file.exists()? { file.read_text()? } else { "" }
  file.write(before + line + "\n")?
}

proc add_pane(w: World, pane: Str, shell: Str, child: Str, command: Str) -> Result[Unit, Error] {
  append(fp"{w.root}/panes", f"{pane} {shell} {w.wd}")?
  if child != "" {
    fp"{w.root}/pgrep.{shell}".write(child + "\n")?
    fp"{w.root}/ps.command.{child}".write(command + "\n")?
  }
  Ok()
}

proc started(w: World, child: Str, at: Int) -> Result[Unit, Error] {
  fp"{w.root}/ps.lstart.{child}".write(time.format(at * 1000000, "%a %b %e %H:%M:%S %Y")? + "\n")
}

proc iso(at: Int) -> Result[Str, Error] {
  Ok(time.format(at * 1000000, "%FT%T", utc: true)? + ".250000+00:00")
}

proc agy_db(w: World, status: Str, age: Int, continued: Int?) -> Result[Unit, Error] {
  let modified = iso(time.now() - age * 1000)?
  let directory = fp"{w.home}/.gemini/antigravity-cli"
  sql(fp"{directory}/conversation_summaries.db", [
    "create table conversation_summaries (conversation_id text, status text, last_modified_time text, step_count integer, workspace_uris text)",
    f"insert into conversation_summaries values ('conv-1', {lit(status)}, {lit(modified)}, 7, {lit(f"[\"file://{w.wd}\"]")})"
  ])?
  var history = ""
  if continued != null {
    history = "{\"conversationId\": \"conv-1\", \"display\": \"continue\", \"timestamp\": " + f"{time.now() - (continued ?? 0) * 1000}" + "}\n"
  }
  fp"{directory}/history.jsonl".write(history)?
  Ok()
}

proc devin_db(w: World, activity: Int, continued: Int?) -> Result[Unit, Error] {
  let now = time.now() / 1000
  var statements = [
    "create table sessions (id text, working_directory text, last_activity_at integer)",
    "create table prompt_history (session_id text, content text, timestamp integer)",
    f"insert into sessions values ('dev-1', {lit(w.wd)}, {now - activity})"
  ]
  if continued != null {
    statements += [f"insert into prompt_history values ('dev-1', 'continue', {now - (continued ?? 0)})"]
  }
  sql(fp"{w.home}/.local/share/devin/cli/sessions.db", statements)
}

pure opencode_path(w: World) -> Path {
  fp"{w.home}/.local/share/opencode/opencode.db"
}

proc opencode_db(w: World) -> Result[Unit, Error] {
  sql(opencode_path(w), [
    "create table session_v2 (id text, directory text, time_created integer, time_updated integer, title text)",
    "create table kv (key text, value text)",
    "create table session_message (session_id text, type text, data text, time_created integer)"
  ])
}

proc add_session(w: World, id: Str, created: Int, updated: Int) -> Result[Unit, Error] {
  sql(opencode_path(w), [f"insert into session_v2 values ({lit(id)}, {lit(w.wd)}, {created}, {updated}, 'A session')"])
}

proc add_goal(w: World, id: Str, status: Str, age: Int) -> Result[Unit, Error] {
  let updated = time.now() - age * 1000
  let value = "{\"objective\": \"do the work\", \"status\": \"" + status + "\", \"updatedAt\": " + f"{updated}" + "}"
  sql(opencode_path(w), [f"insert into kv values ({lit(GOAL_PREFIX + id)}, {lit(value)})"])
}

proc add_message(w: World, id: Str, data: Str, created: Int) -> Result[Unit, Error] {
  sql(opencode_path(w), [f"insert into session_message values ({lit(id)}, 'synthetic', {lit(data)}, {created})"])
}

proc opencode_pane(w: World, id: Str, status: Str, age: Int) -> Result[Unit, Error] {
  let begun = time.now() - 3600000
  add_pane(w, "%2", "200", "201", "opencode")?
  started(w, "201", begun)?
  opencode_db(w)?
  add_session(w, id, begun, begun)?
  add_goal(w, id, status, age)
}

proc run_tool(w: World, extra: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([tool.display(), "--workdir", w.wd] + extra, w.work, overlay: overlay(w)?)
}

proc log(w: World) -> Result[List[Str], Error] {
  let file = fp"{w.root}/tmux.log"
  Ok(if file.exists()? { file.read_text()?.lines() } else { [] })
}

proc sends(w: World) -> Result[List[Str], Error] {
  Ok([line for line in log(w)? if line.starts_with("send-keys")])
}

pure continue_keys() -> List[Str] {
  ["send-keys -t %2 C-u", "send-keys -t %2 -l continue", "send-keys -t %2 Enter"]
}

proc ok_run(label: Str, ran: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.same_int(f"{label} {ran.err}", ran.code, 0)
}

proc prompt_start(w: World, extra: List[Str]) -> Result[Prompt, Error] {
  let pty = unix.open_pty()?
  let argv = [tool.display(), "--workdir", w.wd] + extra
  let command = process.command_argv(argv[0], argv, cwd: w.work, env: environment(w)?)
  let child = unix.spawn_with_tty(command, pty.name)?
  unix.close_fd(pty.replica)?
  let seen = xsh_test.pty_read(pty.master, "[y/N] ", 1200)?
  xsh_test.has("prompt", seen.text, "[y/N] ")?
  Ok(Prompt(master: pty.master, pid: child.pid, text: seen.text))
}

proc prompt_finish(prompt: Prompt, answer: Str) -> Result[xsh_test.Run, Error] {
  let _ = unix.write_fd(prompt.master, bytes.from_text(answer + "\n"))?
  let rest = xsh_test.pty_read(prompt.master, "", 1200, before: prompt.text)?
  xsh_test.expect(rest.closed, "the supervisor did not finish")?
  var ended: List[xsh_test.Reaped] = []
  for _ in range(400) {
    ended = [event for event in unix.reap_child_events()? if event.pid == prompt.pid]
    break when ended.len() > 0
    time.sleep(25ms)?
  }
  xsh_test.same_int("reaped children", ended.len(), 1)?
  unix.close_fd(prompt.master)?
  Ok(xsh_test.Run(code: ended[0].status.exit_code()?, out: rest.text, err: ""))
}

proc background(w: World, extra: List[Str]) -> Result[ProcessHandle, Error] {
  let argv = [tool.display(), "--workdir", w.wd] + extra
  Ok(spawn process.command_argv(argv[0], argv, cwd: w.work, env: environment(w)?, stdin: p"/dev/null",
                                stdout: fp"{w.root}/stdout", stderr: fp"{w.root}/stderr")?)
}

proc blocked(w: World, subject: Str) -> Result[Unit, Error] {
  fp"{w.root}/block".write(subject)?
  for _ in range(500) {
    return Ok() when fp"{w.root}/blocked".exists()?
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed("the fake tmux never blocked"))
}

proc find_pane_matches_workdir_and_harness(base: Path) -> Result[Unit, Error] {
  let w = world(base, "pane")?
  append(fp"{w.root}/panes", "%1 100 /other")?
  add_pane(w, "%2", "200", "201", "agy")?
  add_pane(w, "%3", "300", "301", "devin")?
  agy_db(w, IDLE, 300, null)?
  devin_db(w, 600, null)?
  xsh_test.has("agy", run_tool(w, ["agy", "--yes", "--dry-run"])?.out, "agy conv-1 in %2:")?
  xsh_test.has("devin", run_tool(w, ["devin", "--yes", "--dry-run"])?.out, "devin dev-1 in %3:")?
  xsh_test.has("opencode", run_tool(w, ["opencode", "--yes", "--dry-run"])?.out, "no agent session in")
}

proc agy_running_is_not_stopped(base: Path) -> Result[Unit, Error] {
  let w = world(base, "agy-running")?
  add_pane(w, "%2", "200", "201", "agy")?
  agy_db(w, RUNNING, 0, null)?
  let ran = run_tool(w, ["agy", "--yes", "--dry-run"])?
  ok_run("status", ran)?
  xsh_test.has("session", ran.out, "agy conv-1 active: status=CASCADE_RUN_STATUS_RUNNING steps=7; no action")?
  xsh_test.same_int("sends", sends(w)?.len(), 0)
}

proc agy_idle_and_stale_is_stopped(base: Path) -> Result[Unit, Error] {
  let w = world(base, "agy-idle")?
  add_pane(w, "%2", "200", "201", "agy")?
  agy_db(w, IDLE, 300, null)?
  let ran = run_tool(w, ["agy", "--yes", "--dry-run"])?
  ok_run("status", ran)?
  xsh_test.has("stopped", ran.out, "agy conv-1 stopped: status=CASCADE_RUN_STATUS_IDLE steps=7; would send continue to %2")?
  let fresh = world(base, "agy-idle-fresh")?
  add_pane(fresh, "%2", "200", "201", "agy")?
  agy_db(fresh, IDLE, 30, null)?
  xsh_test.has("idle but recent", run_tool(fresh, ["agy", "--yes", "--dry-run"])?.out, "active:")
}

proc agy_recent_continue_reported_in_seconds(base: Path) -> Result[Unit, Error] {
  let recent = world(base, "agy-recent")?
  add_pane(recent, "%2", "200", "201", "agy")?
  agy_db(recent, IDLE, 300, 30)?
  xsh_test.has("30s ago", run_tool(recent, ["agy", "--yes", "--dry-run"])?.out, "continue was just sent")?
  let older = world(base, "agy-older")?
  add_pane(older, "%2", "200", "201", "agy")?
  agy_db(older, IDLE, 300, 150)?
  xsh_test.has("150s ago", run_tool(older, ["agy", "--yes", "--dry-run"])?.out, "would send continue")
}

proc devin_recent_activity_is_not_stopped(base: Path) -> Result[Unit, Error] {
  let w = world(base, "devin-recent")?
  add_pane(w, "%3", "300", "301", "devin")?
  devin_db(w, 20, null)?
  let ran = run_tool(w, ["devin", "--yes", "--dry-run"])?
  ok_run("status", ran)?
  xsh_test.has("session", ran.out, "devin dev-1 active: last_activity=")?
  xsh_test.has("session", ran.out, "no action")
}

proc devin_stale_is_stopped_with_continue_record(base: Path) -> Result[Unit, Error] {
  let older = world(base, "devin-older")?
  add_pane(older, "%3", "300", "301", "devin")?
  devin_db(older, 600, 300)?
  xsh_test.has("300s ago", run_tool(older, ["devin", "--yes", "--dry-run"])?.out, "devin dev-1 stopped: last_activity=")?
  let recent = world(base, "devin-recent-continue")?
  add_pane(recent, "%3", "300", "301", "devin")?
  devin_db(recent, 600, 30)?
  xsh_test.has("30s ago", run_tool(recent, ["devin", "--yes", "--dry-run"])?.out, "continue was just sent")
}

proc detect_opencode_session_picks_most_recently_updated(base: Path) -> Result[Unit, Error] {
  let w = world(base, "detect")?
  let old = time.now() - 7200000
  let new = time.now() - 3600000
  add_pane(w, "%2", "200", "201", "opencode")?
  add_pane(w, "%3", "300", "301", "opencode")?
  started(w, "201", old)?
  started(w, "301", new)?
  opencode_db(w)?
  add_session(w, "ses-old", old, 1000)?
  add_session(w, "ses-new", new, 2000)?
  add_goal(w, "ses-old", "paused", 600)?
  add_goal(w, "ses-new", "paused", 600)?
  let ran = run_tool(w, ["opencode", "--yes", "--dry-run"])?
  ok_run("status", ran)?
  xsh_test.has("session", ran.out, "found opencode ses-new in %3: goal paused: do the work")
}

proc goal_failure(base: Path, label: Str, value: Str?) -> Result[xsh_test.Run, Error] {
  let w = world(base, label)?
  let begun = time.now() - 3600000
  add_pane(w, "%2", "200", "201", "opencode")?
  started(w, "201", begun)?
  opencode_db(w)?
  add_session(w, label, begun, begun)?
  if value != null {
    sql(opencode_path(w), [f"insert into kv values ({lit(GOAL_PREFIX + label)}, {lit(value ?? "")})"])?
  }
  run_tool(w, ["opencode", "--yes", "--dry-run"])
}

proc goal_state_rejects_malformed_json(base: Path) -> Result[Unit, Error] {
  let string = goal_failure(base, "ses-1", "\"not an object\"")?
  xsh_test.same_int("string goal", string.code, 1)?
  xsh_test.has("string goal", string.err, "session-supervisor: invalid goal for session ses-1")?
  let typed = goal_failure(base, "ses-2", "{\"status\":\"paused\",\"updatedAt\":true,\"objective\":3}")?
  xsh_test.same_int("typed goal", typed.code, 1)?
  xsh_test.has("typed goal", typed.err, "session-supervisor: invalid goal for session ses-2")?
  let status = goal_failure(base, "ses-5", "{\"status\":\"gone\",\"updatedAt\":1,\"objective\":\"x\"}")?
  xsh_test.has("status goal", status.err, "invalid goal for session ses-5")?
  let corrupt = goal_failure(base, "ses-4", "{")?
  xsh_test.same_int("corrupt goal", corrupt.code, 1)?
  xsh_test.has("corrupt goal", corrupt.err, "session-supervisor: corrupt goal for session ses-4")?
  let missing = goal_failure(base, "ses-3", null)?
  xsh_test.same_int("missing goal", missing.code, 0)?
  xsh_test.has("missing goal", missing.out, "no agent session in")
}

proc resume_messages(base: Path, label: Str, resumed_age: Int) -> Result[xsh_test.Run, Error] {
  let w = world(base, label)?
  opencode_pane(w, "ses-1", "paused", 600)?
  let created = time.now() - resumed_age * 1000
  add_message(w, "ses-1", "{\"metadata\": {\"source\": \"goal\"}, \"text\": \"The user resumed the goal.\", \"time\": {\"created\": " + f"{created}" + "}}", created)?
  let later = time.now()
  add_message(w, "ses-1", "\"a string\"", later)?
  add_message(w, "ses-1", "{\"metadata\": \"wrong\", \"text\": \"The user resumed the goal.\"}", later)?
  add_message(w, "ses-1", "{\"metadata\": {\"source\": \"goal\"}, \"text\": 7}", later)?
  add_message(w, "ses-1", "{\"metadata\": {\"source\": \"goal\"}, \"text\": \"The user resumed the goal.\", \"time\": {\"created\": \"bad\"}}", later)?
  run_tool(w, ["opencode", "--yes", "--dry-run"])
}

proc opencode_last_resume_ignores_malformed_messages(base: Path) -> Result[Unit, Error] {
  let older = resume_messages(base, "resume-older", 600)?
  ok_run("older", older)?
  xsh_test.has("resumed 600s ago", older.out, "would send continue")?
  let recent = resume_messages(base, "resume-recent", 30)?
  ok_run("recent", recent)?
  xsh_test.has("resumed 30s ago", recent.out, "continue was just sent")
}

proc target_for_opencode_paused_goal(base: Path) -> Result[Unit, Error] {
  let paused = world(base, "paused")?
  opencode_pane(paused, "ses-1", "paused", 600)?
  let ran = run_tool(paused, ["opencode", "--yes"])?
  xsh_test.has("stopped", ran.out, "found opencode ses-1 in %2: goal paused: do the work")?
  xsh_test.same("resume first", sends(paused)?[1], "send-keys -t %2 -l /goal resume")?
  let fresh = world(base, "paused-fresh")?
  opencode_pane(fresh, "ses-1", "paused", 10)?
  xsh_test.has("recent pause", run_tool(fresh, ["opencode", "--yes", "--dry-run"])?.out, "opencode ses-1 active: goal paused")?
  let active = world(base, "active-goal")?
  opencode_pane(active, "ses-1", "active", 600)?
  xsh_test.has("active goal", run_tool(active, ["opencode", "--yes", "--dry-run"])?.out, "opencode ses-1 active: goal active")
}

proc auto_detect_tries_harnesses_in_order(base: Path) -> Result[Unit, Error] {
  let all = world(base, "auto-all")?
  opencode_pane(all, "ses-1", "paused", 600)?
  add_pane(all, "%3", "300", "301", "agy")?
  agy_db(all, IDLE, 300, null)?
  let first = xsh_test.exec([tool.display(), "--workdir", all.wd, "--yes", "--dry-run"], all.work, overlay: overlay(all)?)?
  ok_run("opencode first", first)?
  xsh_test.has("opencode first", first.out, "found opencode ses-1")?
  let rest = world(base, "auto-rest")?
  add_pane(rest, "%2", "200", "201", "agy")?
  add_pane(rest, "%3", "300", "301", "devin")?
  agy_db(rest, IDLE, 300, null)?
  let second = xsh_test.exec([tool.display(), "--workdir", rest.wd, "--yes", "--dry-run"], rest.work, overlay: overlay(rest)?)?
  ok_run("agy before devin", second)?
  xsh_test.has("agy before devin", second.out, "found agy conv-1 in %2")
}

proc interactive_prompt_accepts_and_declines(base: Path) -> Result[Unit, Error] {
  let accepted = world(base, "accept")?
  add_pane(accepted, "%2", "200", "201", "agy")?
  agy_db(accepted, IDLE, 300, null)?
  let yes = prompt_finish(prompt_start(accepted, ["agy"])?, "y")?
  xsh_test.same_int("accept status", yes.code, 0)?
  xsh_test.has("accept", yes.out, "Supervise this session? [y/N] ")?
  xsh_test.has("accept", yes.out, "sent continue")?
  xsh_test.expect(sends(accepted)? == continue_keys(), "the accepted run did not type continue")?
  let declined = world(base, "decline")?
  add_pane(declined, "%2", "200", "201", "agy")?
  agy_db(declined, IDLE, 300, null)?
  let no = prompt_finish(prompt_start(declined, ["agy"])?, "n")?
  xsh_test.same_int("decline status", no.code, 0)?
  xsh_test.has("decline", no.out, "declined; no action")?
  xsh_test.same_int("declined sends", sends(declined)?.len(), 0)
}

proc non_interactive_skips_prompt(base: Path) -> Result[Unit, Error] {
  let w = world(base, "plain")?
  add_pane(w, "%2", "200", "201", "agy")?
  agy_db(w, IDLE, 300, null)?
  let ran = run_tool(w, ["agy"])?
  ok_run("status", ran)?
  xsh_test.lacks("prompt", ran.out, "[y/N]")?
  xsh_test.has("output", ran.out, "sent continue")
}

proc stale_and_recent_continue_guards(base: Path) -> Result[Unit, Error] {
  let recent = world(base, "guard-recent")?
  add_pane(recent, "%2", "200", "201", "agy")?
  agy_db(recent, IDLE, 300, 10)?
  let first = run_tool(recent, ["agy", "--yes"])?
  ok_run("recent status", first)?
  xsh_test.has("recent", first.out, "continue was just sent")?
  xsh_test.same_int("recent sends", sends(recent)?.len(), 0)?
  let active = world(base, "guard-active")?
  add_pane(active, "%2", "200", "201", "agy")?
  agy_db(active, RUNNING, 0, null)?
  let second = run_tool(active, ["agy", "--yes"])?
  ok_run("active status", second)?
  xsh_test.has("active", second.out, "active:")?
  xsh_test.same_int("active sends", sends(active)?.len(), 0)
}

proc fresh_target_prevents_stale_action(base: Path) -> Result[Unit, Error] {
  let w = world(base, "vanish")?
  add_pane(w, "%2", "200", "201", "agy")?
  agy_db(w, IDLE, 300, null)?
  let prompt = prompt_start(w, ["agy"])?
  sql(fp"{w.home}/.gemini/antigravity-cli/conversation_summaries.db", ["delete from conversation_summaries"])?
  let ran = prompt_finish(prompt, "y")?
  xsh_test.same_int("status", ran.code, 0)?
  xsh_test.has("output", ran.out, "agy conv-1 is no longer available; no action")?
  xsh_test.same_int("sends", sends(w)?.len(), 0)
}

proc refresh_uses_confirmed_session_id(base: Path) -> Result[Unit, Error] {
  let w = world(base, "confirmed")?
  add_pane(w, "%2", "200", "201", "agy")?
  agy_db(w, IDLE, 300, null)?
  let prompt = prompt_start(w, ["agy", "--dry-run"])?
  sql(fp"{w.home}/.gemini/antigravity-cli/conversation_summaries.db", [
    f"insert into conversation_summaries values ('conv-2', {lit(RUNNING)}, {lit(iso(time.now())?)}, 99, {lit(f"[\"file://{w.wd}\"]")})"
  ])?
  let ran = prompt_finish(prompt, "y")?
  xsh_test.same_int("status", ran.code, 0)?
  xsh_test.has("output", ran.out, "agy conv-1 stopped: status=CASCADE_RUN_STATUS_IDLE steps=7; would send continue to %2")?
  xsh_test.lacks("output", ran.out, "conv-2")
}

proc dry_run_reports_without_typing(base: Path) -> Result[Unit, Error] {
  let w = world(base, "dry")?
  add_pane(w, "%2", "200", "201", "agy")?
  agy_db(w, IDLE, 300, null)?
  let ran = run_tool(w, ["agy", "--yes", "--dry-run"])?
  ok_run("status", ran)?
  xsh_test.has("output", ran.out, "would send")?
  xsh_test.lacks("output", ran.out, "sent continue")?
  xsh_test.same_int("sends", sends(w)?.len(), 0)
}

pure resume_keys() -> List[Str] {
  ["send-keys -t %2 C-u", "send-keys -t %2 -l /goal resume", "send-keys -t %2 Enter"]
}

proc flip_goal(w: World, id: Str) -> Result[Unit, Error] {
  let value = "{\"objective\": \"do the work\", \"status\": \"active\", \"updatedAt\": " + f"{time.now()}" + "}"
  let script = f"with db = sqlite.open(Path({json.encode(opencode_path(w).display())?}), mode: .ReadWrite)? {{\n" +
               f"  let _ = db.execute(\"update kv set value = ? where key = ?\", [{json.encode(value)?}, {json.encode(GOAL_PREFIX + id)?}])?\n}}\n"
  fp"{w.root}/flip.xsh".write(script)
}

proc supervise_sends_resume_waits_then_continue(base: Path) -> Result[Unit, Error] {
  let w = world(base, "resume")?
  opencode_pane(w, "ses-1", "paused", 600)?
  flip_goal(w, "ses-1")?
  let ran = run_tool(w, ["opencode", "--yes"])?
  ok_run("status", ran)?
  xsh_test.has("output", ran.out, "opencode ses-1 stopped: goal paused: do the work; sent continue to %2")?
  xsh_test.expect(sends(w)? == resume_keys() + continue_keys(), f"sends: {json.encode(sends(w)?)?}")
}

proc supervise_without_active_goal_does_not_send_continue(base: Path) -> Result[Unit, Error] {
  let w = world(base, "no-resume")?
  opencode_pane(w, "ses-1", "paused", 600)?
  let ran = run_tool(w, ["opencode", "--yes"])?
  xsh_test.same_int("status", ran.code, 1)?
  xsh_test.has("stderr", ran.err, "opencode ses-1 did not resume; no continue sent")?
  xsh_test.expect(sends(w)? == resume_keys(), f"sends: {json.encode(sends(w)?)?}")
}

proc supervise_agy_sends_only_continue(base: Path) -> Result[Unit, Error] {
  let w = world(base, "agy-send")?
  add_pane(w, "%2", "200", "201", "agy")?
  agy_db(w, IDLE, 300, null)?
  ok_run("status", run_tool(w, ["agy", "--yes"])?)?
  xsh_test.expect(sends(w)? == continue_keys(), f"sends: {json.encode(sends(w)?)?}")
}

proc send_keys_clears_line_on_interrupt_and_failure(base: Path) -> Result[Unit, Error] {
  let failing = world(base, "clear-failure")?
  add_pane(failing, "%2", "200", "201", "agy")?
  agy_db(failing, IDLE, 300, null)?
  fp"{failing.root}/fail-literal".write("")?
  let ran = run_tool(failing, ["agy", "--yes"])?
  xsh_test.same_int("failure status", ran.code, 1)?
  xsh_test.has("failure", ran.err, "session-supervisor: command failed (1): send failed: ")?
  xsh_test.same("failure cleanup", sends(failing)?[sends(failing)?.len() - 1], "send-keys -t %2 C-u")?
  let interrupted = world(base, "clear-interrupt")?
  add_pane(interrupted, "%2", "200", "201", "agy")?
  agy_db(interrupted, IDLE, 300, null)?
  let child = background(interrupted, ["agy", "--yes"])?
  defer { child.cancel("KILL")? }
  blocked(interrupted, "-l")?
  xsh_test.send_signal(child.pid, "INT")?
  xsh_test.killed_by("interrupt", xsh_test.reaped([child], 10s)?, 2)?
  xsh_test.has("interrupt", fp"{interrupted.root}/stderr".read_text()?, "session-supervisor: interrupted by signal 2")?
  let after = sends(interrupted)?
  xsh_test.same("interrupt cleanup", after[after.len() - 1], "send-keys -t %2 C-u")?
  xsh_test.same_int("interrupt sends", after.len(), 3)
}

proc send_keys_clears_types_and_submits(base: Path) -> Result[Unit, Error] {
  let w = world(base, "keys")?
  add_pane(w, "%2", "200", "201", "agy")?
  agy_db(w, IDLE, 300, null)?
  ok_run("status", run_tool(w, ["agy", "--yes"])?)?
  xsh_test.expect(sends(w)? == continue_keys(), f"sends: {json.encode(sends(w)?)?}")
}

proc help_bare_version_and_usage_error(base: Path) -> Result[Unit, Error] {
  let help = xsh_test.exec([tool.display(), "-h"], source)?
  xsh_test.same_int(help.err, help.code, 0)?
  for option in ["opencode", "agy", "devin", "--workdir", "--stale", "--yes", "--dry-run", "examples:", "signals:", "Maintained by Joshua Li: https://github.com/joshuarli/usr\n"] {
    xsh_test.has("help", help.out, option)?
  }
  xsh_test.has("usage", help.out, "usage: session-supervisor [-h] [--workdir WORKDIR] [--stale STALE] [--yes]")?
  let version = xsh_test.exec([tool.display(), "--version"], source)?
  xsh_test.same_int(version.err, version.code, 0)?
  xsh_test.same("version", version.out, "session-supervisor 0.2.0 (9fe43136)\n")?
  let bad = xsh_test.exec([tool.display(), "bogus"], source)?
  xsh_test.same_int("usage error", bad.code, 2)?
  xsh_test.has("usage error", bad.err, "bogus")?
  xsh_test.has("usage error", bad.err, "-h")?
  xsh_test.has("usage error", bad.err, "session-supervisor: error: argument harness: invalid choice: 'bogus' (choose from 'opencode', 'agy', 'devin')")?
  let stale = xsh_test.exec([tool.display(), "--stale", "x"], source)?
  xsh_test.same_int("stale status", stale.code, 2)?
  xsh_test.has("stale", stale.err, "argument --stale: invalid int value: 'x'")?
  let extra = xsh_test.exec([tool.display(), "agy", "devin", "--bogus"], source)?
  xsh_test.has("extra", extra.err, "unrecognized arguments: devin --bogus")?
  let missing = xsh_test.exec([tool.display(), "--workdir"], source)?
  xsh_test.has("missing", missing.err, "argument --workdir: expected one argument")?
  let literal = xsh_test.exec([tool.display(), "--", "agy", "--version"], source)?
  xsh_test.same_int("literal", literal.code, 2)?
  xsh_test.has("literal", literal.err, "unrecognized arguments: --version")?
  let abbreviated = xsh_test.exec([tool.display(), "--stal", "5", "--ver"], source)?
  xsh_test.same("abbreviated", abbreviated.out, "session-supervisor 0.2.0 (9fe43136)\n")
}

proc help_examples_parse(base: Path) -> Result[Unit, Error] {
  let help = xsh_test.exec([tool.display(), "-h"], source)?
  let examples = [line.trim() for line in help.out.lines() if line.trim().starts_with("session-supervisor")]
  xsh_test.expect(examples.len() > 0, "the help has no examples")?
  for example in examples {
    let words = example.fields()
    let probe = xsh_test.exec([tool.display()] + words[1..words.len()] + ["--version"], source)?
    xsh_test.same_int(f"example {example}: {probe.err}", probe.code, 0)?
  }
  Ok()
}

proc signal_death_contract(base: Path) -> Result[Unit, Error] {
  let w = world(base, "signal")?
  let child = background(w, ["agy", "--yes"])?
  defer { child.cancel("KILL")? }
  blocked(w, "list-panes")?
  xsh_test.send_signal(child.pid, "INT")?
  xsh_test.killed_by("INT", xsh_test.reaped([child], 10s)?, 2)?
  xsh_test.has("stderr", fp"{w.root}/stderr".read_text()?, "session-supervisor: interrupted by signal 2")
}

proc runtime_failure_exits_one_on_stderr(base: Path) -> Result[Unit, Error] {
  let w = world(base, "no-database")?
  add_pane(w, "%2", "200", "201", "agy")?
  let ran = run_tool(w, ["agy", "--yes"])?
  xsh_test.same_int("status", ran.code, 1)?
  xsh_test.has("stderr", ran.err, "session-supervisor: ")?
  xsh_test.same("stdout", ran.out, "")?
  let hung = world(base, "hung")?
  fp"{hung.root}/block".write("list-panes")?
  let timed = run_tool(hung, ["agy", "--yes"])?
  xsh_test.same_int("timeout status", timed.code, 1)?
  xsh_test.has("timeout", timed.err, "session-supervisor: command timed out: ")?
  xsh_test.has("timeout", timed.err, "list-panes")
}

proc corrupt_data_exits_one_without_traceback(base: Path) -> Result[Unit, Error] {
  let naive = world(base, "naive")?
  add_pane(naive, "%2", "200", "201", "agy")?
  agy_db(naive, IDLE, 300, null)?
  sql(fp"{naive.home}/.gemini/antigravity-cli/conversation_summaries.db", ["update conversation_summaries set last_modified_time = '2026-01-02T03:04:05'"])?
  let ran = run_tool(naive, ["agy", "--yes"])?
  xsh_test.same_int("naive status", ran.code, 1)?
  xsh_test.has("naive", ran.err, "session-supervisor: agy conversation conv-1 has a naive last_modified_time")?
  let garbled = world(base, "garbled")?
  add_pane(garbled, "%2", "200", "201", "opencode")?
  opencode_db(garbled)?
  fp"{garbled.root}/ps.lstart.201".write("not a time\n")?
  let bad = run_tool(garbled, ["opencode", "--yes"])?
  xsh_test.same_int("start status", bad.code, 1)?
  xsh_test.has("start", bad.err, "session-supervisor: unparseable process start time: not a time")?
  let invalid = world(base, "invalid-time")?
  add_pane(invalid, "%2", "200", "201", "agy")?
  agy_db(invalid, IDLE, 300, null)?
  sql(fp"{invalid.home}/.gemini/antigravity-cli/conversation_summaries.db", ["update conversation_summaries set last_modified_time = 'yesterday'"])?
  xsh_test.has("invalid", run_tool(invalid, ["agy", "--yes"])?.err, "session-supervisor: Invalid isoformat string: 'yesterday'")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  match name {
    "find-pane-matches-workdir-and-harness" => find_pane_matches_workdir_and_harness(base)
    "agy-running-is-not-stopped" => agy_running_is_not_stopped(base)
    "agy-idle-and-stale-is-stopped" => agy_idle_and_stale_is_stopped(base)
    "agy-recent-continue-reported-in-seconds" => agy_recent_continue_reported_in_seconds(base)
    "devin-recent-activity-is-not-stopped" => devin_recent_activity_is_not_stopped(base)
    "devin-stale-is-stopped-with-continue-record" => devin_stale_is_stopped_with_continue_record(base)
    "detect-opencode-session-picks-most-recently-updated" => detect_opencode_session_picks_most_recently_updated(base)
    "goal-state-rejects-malformed-json" => goal_state_rejects_malformed_json(base)
    "opencode-last-resume-ignores-malformed-messages" => opencode_last_resume_ignores_malformed_messages(base)
    "target-for-opencode-paused-goal" => target_for_opencode_paused_goal(base)
    "auto-detect-tries-harnesses-in-order" => auto_detect_tries_harnesses_in_order(base)
    "interactive-prompt-accepts-and-declines" => interactive_prompt_accepts_and_declines(base)
    "non-interactive-skips-prompt" => non_interactive_skips_prompt(base)
    "stale-and-recent-continue-guards" => stale_and_recent_continue_guards(base)
    "fresh-target-prevents-stale-action" => fresh_target_prevents_stale_action(base)
    "refresh-uses-confirmed-session-id" => refresh_uses_confirmed_session_id(base)
    "dry-run-reports-without-typing" => dry_run_reports_without_typing(base)
    "supervise-sends-resume-waits-then-continue" => supervise_sends_resume_waits_then_continue(base)
    "supervise-without-active-goal-does-not-send-continue" => supervise_without_active_goal_does_not_send_continue(base)
    "supervise-agy-sends-only-continue" => supervise_agy_sends_only_continue(base)
    "send-keys-clears-line-on-interrupt-and-failure" => send_keys_clears_line_on_interrupt_and_failure(base)
    "send-keys-clears-types-and-submits" => send_keys_clears_types_and_submits(base)
    "help-bare-version-and-usage-error" => help_bare_version_and_usage_error(base)
    "help-examples-parse" => help_examples_parse(base)
    "signal-death-contract" => signal_death_contract(base)
    "runtime-failure-exits-one-on-stderr" => runtime_failure_exits_one_on_stderr(base)
    "corrupt-data-exits-one-without-traceback" => corrupt_data_exits_one_without_traceback(base)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "find-pane-matches-workdir-and-harness", "agy-running-is-not-stopped", "agy-idle-and-stale-is-stopped",
  "agy-recent-continue-reported-in-seconds", "devin-recent-activity-is-not-stopped", "devin-stale-is-stopped-with-continue-record",
  "detect-opencode-session-picks-most-recently-updated", "goal-state-rejects-malformed-json",
  "opencode-last-resume-ignores-malformed-messages", "target-for-opencode-paused-goal", "auto-detect-tries-harnesses-in-order",
  "interactive-prompt-accepts-and-declines", "non-interactive-skips-prompt", "stale-and-recent-continue-guards",
  "fresh-target-prevents-stale-action", "refresh-uses-confirmed-session-id", "dry-run-reports-without-typing",
  "supervise-sends-resume-waits-then-continue", "supervise-without-active-goal-does-not-send-continue",
  "supervise-agy-sends-only-continue", "send-keys-clears-line-on-interrupt-and-failure", "send-keys-clears-types-and-submits",
  "help-bare-version-and-usage-error", "help-examples-parse", "signal-death-contract", "runtime-failure-exits-one-on-stderr",
  "corrupt-data-exits-one-without-traceback",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
