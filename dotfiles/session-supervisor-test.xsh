use xsh_test

type Pair = {code: Int, out: Str}

let source = p".".resolve()?
let script = fp"{source}/dotfiles/base/.local/bin/session-supervisor"
let python = process.which("python3")?
let adapter = r"""
import argparse
import contextlib
import datetime as dt
import io
import json
import sqlite3
import sys
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest import mock

scenario, script, root = sys.argv[1], sys.argv[2], Path(sys.argv[3])
loader = SourceFileLoader("session_supervisor", script)
spec = spec_from_loader(loader.name, loader)
supervisor = module_from_spec(spec)
loader.exec_module(supervisor)
workdir = root / "work"
workdir.mkdir()


def args(harness=None, **overrides):
    values = {"harness": harness, "workdir": str(workdir), "stale": supervisor.STALE_SECONDS, "yes": True, "dry_run": False}
    values.update(overrides)
    return argparse.Namespace(**values)


def target(harness="opencode", stopped=True, last_continue=0.0, **overrides):
    values = {"harness": harness, "pane": "%2", "id": "ses-1", "detail": "goal paused: do the work", "stopped": stopped,
              "last_continue": last_continue, "action": "resume" if harness == "opencode" else "continue"}
    values.update(overrides)
    return values


def run_execute(arguments, targets, fresh="default", **patches):
    stdout = io.StringIO()
    stderr = io.StringIO()
    refreshed = (targets[-1] if targets else None) if fresh == "default" else fresh
    defaults = {
        "target_for": mock.patch.object(supervisor, "target_for", side_effect=targets),
        "refresh_target": mock.patch.object(supervisor, "refresh_target", side_effect=[refreshed]),
        "supervise": mock.patch.object(supervisor, "supervise", return_value=True),
        "isatty": mock.patch.object(supervisor.sys.stdin, "isatty", return_value=False),
    }
    for name, patcher in patches.items():
        defaults[name] = patcher
    with contextlib.ExitStack() as stack:
        for patcher in defaults.values():
            stack.enter_context(patcher)
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = supervisor.execute(arguments)
    return {"code": code, "out": stdout.getvalue(), "err": stderr.getvalue()}


def make_agy(status, modified, steps=7, continue_ms=None):
    db = root / "summaries.db"
    con = sqlite3.connect(db)
    con.execute("create table conversation_summaries (conversation_id text, status text, last_modified_time text, step_count integer, workspace_uris text)")
    con.execute("insert into conversation_summaries values (?, ?, ?, ?, ?)",
                ("conv-1", status, modified.isoformat(), steps, f'["file://{workdir}"]'))
    con.commit()
    con.close()
    history = root / "history.jsonl"
    entries = []
    if continue_ms is not None:
        entries.append({"conversationId": "conv-1", "display": "continue", "timestamp": continue_ms})
    history.write_text("".join(json.dumps(entry) + "\n" for entry in entries))
    return db, history


def make_devin(activity, continue_s=None):
    db = root / "sessions.db"
    con = sqlite3.connect(db)
    con.execute("create table sessions (id text, working_directory text, last_activity_at integer)")
    con.execute("create table prompt_history (session_id text, content text, timestamp integer)")
    con.execute("insert into sessions values (?, ?, ?)", ("dev-1", str(workdir), activity))
    if continue_s is not None:
        con.execute("insert into prompt_history values (?, ?, ?)", ("dev-1", "continue", continue_s))
    con.commit()
    con.close()
    return db


def make_opencode_db():
    db = root / "opencode.db"
    con = sqlite3.connect(db)
    con.execute("create table session_v2 (id text, directory text, time_created integer, time_updated integer, title text)")
    con.execute("create table kv (key text, value text)")
    con.execute("create table session_message (session_id text, type text, data text, time_created integer)")
    con.commit()
    con.close()
    return db


def make_goal(db, session_id, status, age_seconds, objective="do the work"):
    updated = int((dt.datetime.now().timestamp() - age_seconds) * 1000)
    con = sqlite3.connect(db)
    con.execute("insert or replace into session_v2 (id, directory, time_created, time_updated, title) values (?, ?, ?, ?, ?)",
                (session_id, str(workdir), updated, updated, "A session"))
    con.execute("insert or replace into kv values (?, ?)",
                (supervisor.GOAL_KEY_PREFIX + session_id, json.dumps({"objective": objective, "status": status, "updatedAt": updated})))
    con.commit()
    con.close()


def add_message(db, session_id, data, created=None):
    con = sqlite3.connect(db)
    con.execute("insert into session_message values (?, ?, ?, ?)",
                (session_id, "synthetic", data, created or int(dt.datetime.now().timestamp() * 1000)))
    con.commit()
    con.close()


def now():
    return dt.datetime.now().timestamp()


def millis(seconds):
    return int(seconds * 1000)


def find_pane():
    panes = "%1 100 /other\n%2 200 {wd}\n%3 300 {wd}\n".format(wd=workdir)
    outputs = {
        (supervisor.TMUX, "list-panes", "-a", "-F", "#{pane_id} #{pane_pid} #{pane_current_path}"): panes,
        ("pgrep", "-P", "200"): "201\n",
        ("ps", "-o", "command=", "-p", "201"): "agy\n",
        ("pgrep", "-P", "300"): "301\n",
        ("ps", "-o", "command=", "-p", "301"): "devin\n",
    }
    with mock.patch.object(supervisor, "run", side_effect=lambda *a: outputs[a]):
        return {"agy": supervisor.find_pane(str(workdir), "agy") or "None", "devin": supervisor.find_pane(str(workdir), "devin") or "None",
                "opencode": supervisor.find_pane(str(workdir), "opencode") or "None"}


def agy(status, age_minutes, continue_ms=None):
    modified = dt.datetime.now(dt.timezone.utc) - dt.timedelta(minutes=age_minutes)
    db, history = make_agy(status, modified, continue_ms=continue_ms)
    with mock.patch.object(supervisor, "AGY_SUMMARIES", db), mock.patch.object(supervisor, "AGY_HISTORY", history):
        session_id, stopped, last_continue, _ = supervisor.agy_state(str(workdir))
    return {"id": session_id, "stopped": stopped, "last_continue": last_continue, "age_ms": millis(now() - last_continue)}


def devin(activity_age, continue_age=None):
    db = make_devin(int(now()) - activity_age, None if continue_age is None else int(now()) - continue_age)
    with mock.patch.object(supervisor, "DEVIN_SESSIONS", db):
        session_id, stopped, last_continue, _ = supervisor.devin_state(str(workdir))
    return {"id": session_id, "stopped": stopped, "last_continue": last_continue, "age_ms": millis(now() - last_continue)}


def detect_opencode():
    db = make_opencode_db()
    make_goal(db, "ses-old", "paused", 600)
    make_goal(db, "ses-new", "active", 600)
    con = sqlite3.connect(db)
    con.execute("update session_v2 set time_updated = 1000 where id = 'ses-old'")
    con.execute("update session_v2 set time_updated = 2000 where id = 'ses-new'")
    con.commit()
    con.close()
    with mock.patch.object(supervisor, "OPENCODE_DB", db), mock.patch.object(
        supervisor, "find_panes", return_value=[("%2", "201"), ("%3", "301")]
    ), mock.patch.object(supervisor, "pane_session", side_effect=["ses-old", "ses-new"]):
        found = supervisor.detect_opencode_session(str(workdir))
    return {"id": found["id"], "pane": found["pane"]}


def goal_state():
    db = make_opencode_db()
    con = sqlite3.connect(db)
    con.execute("insert into kv values (?, ?)", (supervisor.GOAL_KEY_PREFIX + "ses-1", '"not an object"'))
    con.execute("insert into kv values (?, ?)", (supervisor.GOAL_KEY_PREFIX + "ses-2", '{"status":"paused","updatedAt":true,"objective":3}'))
    con.commit()
    con.close()
    raised = {}
    with mock.patch.object(supervisor, "OPENCODE_DB", db):
        for name in ("ses-1", "ses-2", "ses-3"):
            try:
                supervisor.goal_state(name)
                raised[name] = "none"
            except Exception as exc:
                raised[name] = type(exc).__name__
    return {"raised": raised, "not_found_is_value_error": issubclass(supervisor.SessionNotFound, ValueError)}


def last_resume():
    db = make_opencode_db()
    created = int((now() - 600) * 1000)
    add_message(db, "ses-1", json.dumps({"metadata": {"source": "goal"}, "text": "The user resumed the goal.", "time": {"created": created}}), created)
    add_message(db, "ses-1", '"a string"')
    add_message(db, "ses-1", '{"metadata": "wrong", "text": "The user resumed the goal."}')
    add_message(db, "ses-1", '{"metadata": {"source": "goal"}, "text": 7}')
    add_message(db, "ses-1", '{"metadata": {"source": "goal"}, "text": "The user resumed the goal.", "time": {"created": "bad"}}')
    with mock.patch.object(supervisor, "OPENCODE_DB", db):
        last = supervisor.opencode_last_resume("ses-1")
    return {"age_ms": millis(now() - last)}


def target_for_paused():
    db = make_opencode_db()
    make_goal(db, "ses-1", "paused", 600)
    session = {"pane": "%2", "id": "ses-1", "title": "A session", "updated": 1}
    with mock.patch.object(supervisor, "OPENCODE_DB", db), mock.patch.object(supervisor, "detect_opencode_session", return_value=session):
        found = supervisor.target_for("opencode", str(workdir), 180)
    return {"stopped": found["stopped"], "action": found["action"]}


def auto_detect():
    calls = []
    agy_target = target("agy")

    def fake(harness, wd, stale):
        calls.append(harness)
        return agy_target if harness == "agy" else None

    result = run_execute(args(), [None], target_for=mock.patch.object(supervisor, "target_for", side_effect=fake))
    return {"code": result["code"], "out": result["out"], "calls": calls[:2]}


def interactive():
    outcomes = {}
    for answer in (True, False):
        with mock.patch.object(supervisor, "confirm", return_value=answer):
            result = run_execute(args(yes=False), [target(), target()] if answer else [target()],
                                 isatty=mock.patch.object(supervisor.sys.stdin, "isatty", return_value=True))
        outcomes["accept" if answer else "decline"] = {"code": result["code"], "out": result["out"]}
    return outcomes


def non_interactive():
    with mock.patch.object(supervisor, "confirm") as confirm:
        result = run_execute(args(yes=False), [target(), target()])
    return {"code": result["code"], "out": result["out"], "confirmed": confirm.called}


def guards():
    recent = target(last_continue=now() - 10)
    first = run_execute(args(), [recent, recent])
    active = target(stopped=False)
    second = run_execute(args(), [active, active])
    return {"recent": {"code": first["code"], "out": first["out"]}, "active": {"code": second["code"], "out": second["out"]}}


def fresh():
    result = run_execute(args(), [target()], fresh=None)
    return {"code": result["code"], "out": result["out"]}


def refresh():
    goal = {"status": "paused", "updatedAt": int((now() - 600) * 1000), "objective": "do the work"}
    with mock.patch.object(supervisor, "goal_state", return_value=goal) as state, mock.patch.object(
        supervisor, "opencode_last_resume", return_value=0.0
    ):
        found = supervisor.refresh_target(target(), str(workdir), 180)
    return {"calls": [list(call.args) for call in state.call_args_list], "id": found["id"]}


def dry_run():
    result = run_execute(args(dry_run=True), [target(), target()])
    return {"code": result["code"], "out": result["out"]}


def supervise(harness, active):
    calls = []
    with mock.patch.object(supervisor, "send_keys", side_effect=lambda pane, text: calls.append([pane, text])), mock.patch.object(
        supervisor, "wait_for_active", return_value=active
    ) as wait:
        returned = supervisor.supervise(target(harness), False)
    return {"returned": returned, "calls": calls, "waited": wait.called}


def clear_line():
    outcomes = {}
    for label, failure in (("interrupt", supervisor.Interrupted(2)), ("failure", RuntimeError("send failed"))):
        calls = []

        def checked(*a, failure=failure, calls=calls):
            calls.append(list(a))
            if "-l" in a:
                raise failure

        def execute(*a, calls=calls):
            calls.append(list(a))
            return mock.Mock(returncode=0, stderr="")

        raised = "none"
        with mock.patch.object(supervisor, "run_checked", side_effect=checked), mock.patch.object(supervisor, "execute_command", side_effect=execute):
            try:
                supervisor.send_keys("%2", "continue")
            except Exception as exc:
                raised = type(exc).__name__
        outcomes[label] = {"raised": raised, "expected": type(failure).__name__, "last": calls[-1], "tmux": supervisor.TMUX}
    return outcomes


def send_keys():
    calls = []
    with mock.patch.object(supervisor, "run_checked", side_effect=lambda *a: calls.append(list(a))):
        supervisor.send_keys("%2", "continue")
    return {"calls": calls, "tmux": supervisor.TMUX}


def help_examples():
    help_text = supervisor.build_parser().format_help()
    examples = [line.strip() for line in help_text.splitlines() if line.strip().startswith("session-supervisor")]
    import shlex
    failed = []
    for example in examples:
        try:
            supervisor.build_parser().parse_args(shlex.split(example)[1:])
        except SystemExit:
            failed.append(example)
    return {"examples": examples, "failed": failed}


def main_failure(error):
    stderr = io.StringIO()
    with mock.patch.object(sys, "argv", ["session-supervisor", "agy"]), mock.patch.object(supervisor, "execute", side_effect=error), \
         contextlib.redirect_stderr(stderr):
        code = supervisor.main()
    return {"code": code, "err": stderr.getvalue()}


scenarios = {
    "find-pane": find_pane,
    "agy-running": lambda: agy("CASCADE_RUN_STATUS_RUNNING", 0),
    "agy-idle": lambda: agy("CASCADE_RUN_STATUS_IDLE", 5),
    "agy-continue": lambda: agy("CASCADE_RUN_STATUS_IDLE", 5, continue_ms=int(now() * 1000) - 30_000),
    "devin-recent": lambda: devin(20),
    "devin-stale": lambda: devin(600, 300),
    "detect-opencode": detect_opencode,
    "goal-state": goal_state,
    "last-resume": last_resume,
    "target-for-paused": target_for_paused,
    "auto-detect": auto_detect,
    "interactive": interactive,
    "non-interactive": non_interactive,
    "guards": guards,
    "fresh": fresh,
    "refresh": refresh,
    "dry-run": dry_run,
    "supervise-opencode": lambda: supervise("opencode", True),
    "supervise-inactive": lambda: supervise("opencode", False),
    "supervise-agy": lambda: supervise("agy", True),
    "clear-line": clear_line,
    "send-keys": send_keys,
    "help-examples": help_examples,
    "runtime-failure": lambda: main_failure(RuntimeError("missing session")),
    "corrupt-data": lambda: main_failure(ValueError("bad timestamp")),
}
print(json.dumps(scenarios[scenario]()))
"""
let blocked_main = r"""
import importlib.machinery, importlib.util, sys, time
loader = importlib.machinery.SourceFileLoader('s', sys.argv[1])
spec = importlib.util.spec_from_loader('s', loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
def blocked(args):
    print('ready', flush=True)
    time.sleep(10)
m.execute = blocked
sys.argv = ['session-supervisor']
sys.exit(m.main())
"""

proc facts(name: Str, root: Path) -> Result[Any, Error] {
  let result = xsh_test.exec([python.display(), "-I", "-B", "-c", adapter, name, script.display(), root.display()], source, limit: 60s)?
  xsh_test.same_int(f"{name} {result.err}", result.code, 0)?
  json.decode(result.out)?
}

proc text(facts: Any, keys: List[Any]) -> Result[Str, Error] {
  json.get(facts, keys, "").require(Str)
}

proc whole(facts: Any, keys: List[Any]) -> Result[Int, Error] {
  json.get(facts, keys, 0).require(Int)
}

proc flag(facts: Any, keys: List[Any]) -> Result[Bool, Error] {
  json.get(facts, keys, false).require(Bool)
}

proc words(facts: Any, keys: List[Any]) -> Result[List[Str], Error] {
  json.get(facts, keys, []).require(List[Str])
}

proc near(label: Str, got: Int, want: Int, delta: Int) -> Result[Unit, Error] {
  xsh_test.expect(got >= want - delta and got <= want + delta, f"{label}: {got} is not within {delta} of {want}")
}

proc find_pane_matches_workdir_and_harness(root: Path) -> Result[Unit, Error] {
  let found = facts("find-pane", root)?
  xsh_test.same("agy", text(found, ["agy"])?, "%2")?
  xsh_test.same("devin", text(found, ["devin"])?, "%3")?
  xsh_test.same("opencode", text(found, ["opencode"])?, "None")
}

proc agy_running_is_not_stopped(root: Path) -> Result[Unit, Error] {
  let found = facts("agy-running", root)?
  xsh_test.same("session", text(found, ["id"])?, "conv-1")?
  xsh_test.expect(!flag(found, ["stopped"])?, "a running session is stopped")?
  xsh_test.same_int("last continue", whole(found, ["last_continue"])?, 0)
}

proc agy_idle_and_stale_is_stopped(root: Path) -> Result[Unit, Error] {
  xsh_test.expect(flag(facts("agy-idle", root)?, ["stopped"])?, "an idle stale session is not stopped")
}

proc agy_recent_continue_reported_in_seconds(root: Path) -> Result[Unit, Error] {
  let found = facts("agy-continue", root)?
  xsh_test.expect(flag(found, ["stopped"])?, "the session is not stopped")?
  near("seconds since continue", whole(found, ["age_ms"])?, 30000, 2000)
}

proc devin_recent_activity_is_not_stopped(root: Path) -> Result[Unit, Error] {
  let found = facts("devin-recent", root)?
  xsh_test.same("session", text(found, ["id"])?, "dev-1")?
  xsh_test.expect(!flag(found, ["stopped"])?, "a recently active session is stopped")?
  xsh_test.same_int("last continue", whole(found, ["last_continue"])?, 0)
}

proc devin_stale_is_stopped_with_continue_record(root: Path) -> Result[Unit, Error] {
  let found = facts("devin-stale", root)?
  xsh_test.expect(flag(found, ["stopped"])?, "a stale session is not stopped")?
  near("seconds since continue", whole(found, ["age_ms"])?, 300000, 2000)
}

proc detect_opencode_session_picks_most_recently_updated(root: Path) -> Result[Unit, Error] {
  let found = facts("detect-opencode", root)?
  xsh_test.same("session", text(found, ["id"])?, "ses-new")?
  xsh_test.same("pane", text(found, ["pane"])?, "%3")
}

proc goal_state_rejects_malformed_json(root: Path) -> Result[Unit, Error] {
  let found = facts("goal-state", root)?
  xsh_test.same("string goal", text(found, ["raised", "ses-1"])?, "ValueError")?
  xsh_test.same("typed goal", text(found, ["raised", "ses-2"])?, "ValueError")?
  xsh_test.same("missing goal", text(found, ["raised", "ses-3"])?, "SessionNotFound")
}

proc opencode_last_resume_ignores_malformed_messages(root: Path) -> Result[Unit, Error] {
  near("seconds since resume", whole(facts("last-resume", root)?, ["age_ms"])?, 600000, 2000)
}

proc target_for_opencode_paused_goal(root: Path) -> Result[Unit, Error] {
  let found = facts("target-for-paused", root)?
  xsh_test.expect(flag(found, ["stopped"])?, "a paused goal is not stopped")?
  xsh_test.same("action", text(found, ["action"])?, "resume")
}

proc auto_detect_tries_harnesses_in_order(root: Path) -> Result[Unit, Error] {
  let found = facts("auto-detect", root)?
  xsh_test.same_int("status", whole(found, ["code"])?, 0)?
  xsh_test.expect(words(found, ["calls"])? == ["opencode", "agy"], "the harness order differs")?
  xsh_test.has("output", text(found, ["out"])?, "agy")
}

proc interactive_prompt_accepts_and_declines(root: Path) -> Result[Unit, Error] {
  let found = facts("interactive", root)?
  xsh_test.same_int("accept status", whole(found, ["accept", "code"])?, 0)?
  xsh_test.has("accept", text(found, ["accept", "out"])?, "sent continue")?
  xsh_test.same_int("decline status", whole(found, ["decline", "code"])?, 0)?
  xsh_test.has("decline", text(found, ["decline", "out"])?, "declined")
}

proc non_interactive_skips_prompt(root: Path) -> Result[Unit, Error] {
  let found = facts("non-interactive", root)?
  xsh_test.same_int("status", whole(found, ["code"])?, 0)?
  xsh_test.expect(!flag(found, ["confirmed"])?, "a non-interactive run prompted")?
  xsh_test.has("output", text(found, ["out"])?, "sent continue")
}

proc stale_and_recent_continue_guards(root: Path) -> Result[Unit, Error] {
  let found = facts("guards", root)?
  xsh_test.same_int("recent status", whole(found, ["recent", "code"])?, 0)?
  xsh_test.has("recent", text(found, ["recent", "out"])?, "continue was just sent")?
  xsh_test.same_int("active status", whole(found, ["active", "code"])?, 0)?
  xsh_test.has("active", text(found, ["active", "out"])?, "active:")
}

proc fresh_target_prevents_stale_action(root: Path) -> Result[Unit, Error] {
  let found = facts("fresh", root)?
  xsh_test.same_int("status", whole(found, ["code"])?, 0)?
  xsh_test.has("output", text(found, ["out"])?, "no longer available")
}

proc refresh_uses_confirmed_session_id(root: Path) -> Result[Unit, Error] {
  let found = facts("refresh", root)?
  xsh_test.expect(json.encode(json.get(found, ["calls"], []))? == "[[\"ses-1\"]]", f"goal_state calls: {json.encode(json.get(found, ["calls"], []))?}")?
  xsh_test.same("session", text(found, ["id"])?, "ses-1")
}

proc dry_run_reports_without_typing(root: Path) -> Result[Unit, Error] {
  let found = facts("dry-run", root)?
  xsh_test.same_int("status", whole(found, ["code"])?, 0)?
  xsh_test.has("output", text(found, ["out"])?, "would send")?
  xsh_test.lacks("output", text(found, ["out"])?, "sent continue")
}

proc supervise_sends_resume_waits_then_continue(root: Path) -> Result[Unit, Error] {
  let found = facts("supervise-opencode", root)?
  xsh_test.expect(flag(found, ["returned"])?, "supervise failed")?
  xsh_test.same("calls", json.encode(json.get(found, ["calls"], []))?, "[[\"%2\",\"/goal resume\"],[\"%2\",\"continue\"]]")
}

proc supervise_without_active_goal_does_not_send_continue(root: Path) -> Result[Unit, Error] {
  let found = facts("supervise-inactive", root)?
  xsh_test.expect(!flag(found, ["returned"])?, "supervise succeeded without an active goal")?
  xsh_test.same("calls", json.encode(json.get(found, ["calls"], []))?, "[[\"%2\",\"/goal resume\"]]")
}

proc supervise_agy_sends_only_continue(root: Path) -> Result[Unit, Error] {
  let found = facts("supervise-agy", root)?
  xsh_test.expect(flag(found, ["returned"])?, "supervise failed")?
  xsh_test.same("calls", json.encode(json.get(found, ["calls"], []))?, "[[\"%2\",\"continue\"]]")?
  xsh_test.expect(!flag(found, ["waited"])?, "agy waited for an active goal")
}

proc send_keys_clears_line_on_interrupt_and_failure(root: Path) -> Result[Unit, Error] {
  let found = facts("clear-line", root)?
  for label in ["interrupt", "failure"] {
    xsh_test.same(label, text(found, [label, "raised"])?, text(found, [label, "expected"])?)?
    let want = [text(found, [label, "tmux"])?, "send-keys", "-t", "%2", "C-u"]
    xsh_test.expect(words(found, [label, "last"])? == want, f"{label}: the line was not cleared last")?
  }
  Ok()
}

proc send_keys_clears_types_and_submits(root: Path) -> Result[Unit, Error] {
  let found = facts("send-keys", root)?
  let tmux = text(found, ["tmux"])?
  let want = [[tmux, "send-keys", "-t", "%2", "C-u"], [tmux, "send-keys", "-t", "%2", "-l", "continue"], [tmux, "send-keys", "-t", "%2", "Enter"]]
  xsh_test.same("calls", json.encode(json.get(found, ["calls"], []))?, json.encode(want)?)
}

proc help_bare_version_and_usage_error(root: Path) -> Result[Unit, Error] {
  let help = xsh_test.exec([python.display(), script.display(), "-h"], source)?
  xsh_test.same_int(help.err, help.code, 0)?
  for option in ["opencode", "agy", "devin", "--workdir", "--stale", "--yes", "--dry-run", "examples:", "signals:"] {
    xsh_test.has("help", help.out, option)?
  }
  let version = xsh_test.exec([python.display(), script.display(), "--version"], source)?
  xsh_test.same_int(version.err, version.code, 0)?
  xsh_test.has("version", version.out, "session-supervisor")?
  let bad = xsh_test.exec([python.display(), script.display(), "bogus"], source)?
  xsh_test.same_int("usage error", bad.code, 2)?
  xsh_test.has("usage error", bad.err, "bogus")?
  xsh_test.has("usage error", bad.err, "-h")
}

proc help_examples_parse(root: Path) -> Result[Unit, Error] {
  let found = facts("help-examples", root)?
  xsh_test.expect(words(found, ["examples"])?.len() > 0, "the help has no examples")?
  xsh_test.expect(words(found, ["failed"])?.len() == 0, f"examples do not parse: {json.encode(words(found, ["failed"])?)?}")
}

proc signal_death_contract(root: Path) -> Result[Unit, Error] {
  let output = fp"{root}/ready"
  let child = spawn process.command_argv(python.display(), [python.display(), "-c", blocked_main, script.display()],
                                         stdin: p"/dev/null", stdout: output, stderr: p"/dev/null")?
  defer { child.cancel("KILL")? }
  var ready = false
  for _ in range(300) {
    if output.exists()? and output.read_text()?.trim() == "ready" {
      ready = true
      break
    }
    time.sleep(20ms)?
  }
  xsh_test.expect(ready, "the supervisor never became ready")?
  xsh_test.send_signal(child.pid, "INT")?
  xsh_test.killed_by("INT", xsh_test.reaped([child], 5s)?, 2)
}

proc runtime_failure_exits_one_on_stderr(root: Path) -> Result[Unit, Error] {
  let found = facts("runtime-failure", root)?
  xsh_test.same_int("status", whole(found, ["code"])?, 1)?
  xsh_test.has("stderr", text(found, ["err"])?, "missing session")
}

proc corrupt_data_exits_one_without_traceback(root: Path) -> Result[Unit, Error] {
  let found = facts("corrupt-data", root)?
  xsh_test.same_int("status", whole(found, ["code"])?, 1)?
  xsh_test.has("stderr", text(found, ["err"])?, "bad timestamp")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  match name {
    "find-pane-matches-workdir-and-harness" => find_pane_matches_workdir_and_harness(root)
    "agy-running-is-not-stopped" => agy_running_is_not_stopped(root)
    "agy-idle-and-stale-is-stopped" => agy_idle_and_stale_is_stopped(root)
    "agy-recent-continue-reported-in-seconds" => agy_recent_continue_reported_in_seconds(root)
    "devin-recent-activity-is-not-stopped" => devin_recent_activity_is_not_stopped(root)
    "devin-stale-is-stopped-with-continue-record" => devin_stale_is_stopped_with_continue_record(root)
    "detect-opencode-session-picks-most-recently-updated" => detect_opencode_session_picks_most_recently_updated(root)
    "goal-state-rejects-malformed-json" => goal_state_rejects_malformed_json(root)
    "opencode-last-resume-ignores-malformed-messages" => opencode_last_resume_ignores_malformed_messages(root)
    "target-for-opencode-paused-goal" => target_for_opencode_paused_goal(root)
    "auto-detect-tries-harnesses-in-order" => auto_detect_tries_harnesses_in_order(root)
    "interactive-prompt-accepts-and-declines" => interactive_prompt_accepts_and_declines(root)
    "non-interactive-skips-prompt" => non_interactive_skips_prompt(root)
    "stale-and-recent-continue-guards" => stale_and_recent_continue_guards(root)
    "fresh-target-prevents-stale-action" => fresh_target_prevents_stale_action(root)
    "refresh-uses-confirmed-session-id" => refresh_uses_confirmed_session_id(root)
    "dry-run-reports-without-typing" => dry_run_reports_without_typing(root)
    "supervise-sends-resume-waits-then-continue" => supervise_sends_resume_waits_then_continue(root)
    "supervise-without-active-goal-does-not-send-continue" => supervise_without_active_goal_does_not_send_continue(root)
    "supervise-agy-sends-only-continue" => supervise_agy_sends_only_continue(root)
    "send-keys-clears-line-on-interrupt-and-failure" => send_keys_clears_line_on_interrupt_and_failure(root)
    "send-keys-clears-types-and-submits" => send_keys_clears_types_and_submits(root)
    "help-bare-version-and-usage-error" => help_bare_version_and_usage_error(root)
    "help-examples-parse" => help_examples_parse(root)
    "signal-death-contract" => signal_death_contract(root)
    "runtime-failure-exits-one-on-stderr" => runtime_failure_exits_one_on_stderr(root)
    "corrupt-data-exits-one-without-traceback" => corrupt_data_exits_one_without_traceback(root)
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
