use xsh_test

type Config = {hooks: Map[Any]}
type Reply = {hookSpecificOutput: Map[Str]}

let source = p".".resolve()?
let tool = fp"{source}/dotfiles/base/.local/bin/agent-disk-pressure"
let python = process.which("python3")?
let adapter = r"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace
from typing import Any, cast
from unittest.mock import patch

loader = importlib.machinery.SourceFileLoader("disk_pressure", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, cast(Any, loader))
assert spec and spec.loader
pressure = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = pressure
spec.loader.exec_module(pressure)
T = pressure.THRESHOLD_BYTES
LOW = T - 1
TOTAL = 2**41
mode = sys.argv[2]
directory = Path(sys.argv[3])
data = json.loads(sys.argv[4])
pressure.state_directory = lambda: directory
os.environ["USR_SCOPED_WORKER"] = ""


def notify(available, total=TOTAL, now=10000):
    with patch.object(pressure, "sample_disk", return_value=pressure.Sample("/", available, total)), \
         patch.object(pressure.time, "time", return_value=now):
        return pressure.notification()


def word(notice):
    return "none" if notice is None else "notice"


def present(path):
    return "present" if path.exists() else "absent"


def event(payload):
    stream = SimpleNamespace(buffer=io.BytesIO(json.dumps(payload).encode()))
    output = io.StringIO()
    with patch.object(sys, "stdin", stream), patch.object(sys, "stdout", output):
        assert pressure.hook() == 0
    return output.getvalue()


if mode == "threshold":
    with patch.object(subprocess, "run", side_effect=AssertionError("no subprocess")), \
         patch.object(pressure, "locked", side_effect=AssertionError("no lock needed")):
        for available, total in ((T, TOTAL), (T + 1, TOTAL), (T, T), (TOTAL, TOTAL)):
            print(word(notify(available, total)), present(directory))
    print(word(notify(LOW, LOW + 1)))
elif mode == "statvfs":
    info = SimpleNamespace(f_bavail=9, f_bfree=50, f_blocks=100, f_frsize=4096, f_bsize=4096)
    for platform in ("darwin", "linux"):
        with patch.object(pressure.sys, "platform", platform), patch.object(pressure.os, "statvfs", return_value=info) as read:
            sample = pressure.sample_disk()
            print(platform, read.call_args.args[0], read.call_count, sample.low, sample.available)
    with patch.object(pressure.os, "statvfs", return_value=SimpleNamespace(**(vars(info) | {"f_blocks": 0}))):
        try:
            pressure.sample_disk()
        except ValueError:
            print("ValueError")
        else:
            print("no error")
elif mode == "cooldown":
    for available, now in data:
        print(word(notify(available, now=now)), present(directory / "notice.json"), present(directory / "notice.lock"))
elif mode == "fresh":
    with patch.object(pressure, "sample_disk", side_effect=[pressure.Sample("/", LOW, TOTAL), pressure.Sample("/", T, TOTAL)]):
        print(word(pressure.notification()))
    print(present(directory / "notice.json"))
elif mode == "corrupt":
    directory.mkdir()
    for raw in data:
        (directory / "notice.json").write_text(raw)
        print(word(notify(9)))
elif mode == "hook":
    sampler = {"side_effect": AssertionError("must not sample")} if data["sample"] == "forbidden" else {"return_value": pressure.Sample("/", LOW, TOTAL)}
    with patch.object(pressure, "sample_disk", **sampler):
        for item in data["events"]:
            with patch.dict(os.environ, {"USR_SCOPED_WORKER": "1" if item["scoped"] else ""}):
                output = event(item["payload"])
            print("OUT:" + output.rstrip("\n"))
            print("KEYS:" + (",".join(sorted(json.loads(output))) if output else ""))
    print("STATE:" + present(directory))
elif mode == "failure":
    for target in ("sample_disk", "save_notice"):
        with patch.object(pressure, "sample_disk", return_value=pressure.Sample("/", LOW, TOTAL)), \
             patch.object(pressure, target, side_effect=OSError("fixture error")):
            print("OUT:" + event({"hook_event_name": "PostToolUse"}).rstrip("\n"))
    print(present(directory / "notice.json"))
elif mode == "symlink":
    directory.mkdir()
    sentinel = directory.parent / "keep"
    sentinel.write_text("KEEP")
    for filename in ("notice.lock", "notice.json"):
        link = directory / filename
        if link.exists():
            link.unlink()
        link.symlink_to(sentinel)
        try:
            notify(9)
        except OSError:
            print("OSError", sentinel.read_text())
        else:
            print("no error", sentinel.read_text())
        link.unlink()
elif mode == "notify-once":
    with patch.object(pressure, "sample_disk", return_value=pressure.Sample("/", LOW, TOTAL)):
        print(word(pressure.notification()))
elif mode == "lock":
    with pressure.locked(directory) as acquired:
        print(acquired)
elif mode == "status":
    for available in (LOW, T):
        output = io.StringIO()
        with patch.object(pressure, "sample_disk", return_value=pressure.Sample("/", available, TOTAL)), \
             patch.object(sys, "argv", [sys.argv[1], "status"]), patch.object(sys, "stdout", output):
            code = pressure.main()
        print(code, json.loads(output.getvalue())["below_threshold"])
    print(present(directory))
"""
let fifo_fixture = r"""
import runpy, sys
from pathlib import Path
namespace = runpy.run_path(sys.argv[1])
notify = namespace['notification']
notify.__globals__['state_directory'] = lambda: Path(sys.argv[2])
notify.__globals__['sample_disk'] = lambda: namespace['Sample']('/', int(sys.argv[3]), 2**41)
try:
    notify()
except OSError as error:
    print(error, file=sys.stderr)
    raise SystemExit(2)
raise SystemExit(3)
"""
let threshold = 16 * 1073741824
let low = threshold - 1

type Fifo = {file: Str, available: Int}
type Statuses = {work: Int, notify: Int}

proc adapt(mode: Str, directory: Path, data: Str = "null") -> Result[List[Str], Error] {
  let result = xsh_test.exec([python.display(), "-I", "-B", "-c", adapter, tool.display(), mode, directory.display(), data], source, limit: 60s)?
  xsh_test.same_int(f"{mode} {result.err}", result.code, 0)?
  Ok(result.out.lines())
}

proc event_lines(label: Str, lines: List[Str], expected: List[Str]) -> Result[Unit, Error] {
  xsh_test.expect(lines == expected, f"{label}: expected {json.encode(expected)?}, got {json.encode(lines)?}")
}

proc hook_events(directory: Path, sample: Str, events: Str) -> Result[List[Str], Error] {
  adapt("hook", directory, f"""{{"sample": "{sample}", "events": {events}}}""")
}

proc handler_check(label: Str, command: Str, event: Str, home: Path) -> Result[Unit, Error] {
  let result = xsh_test.exec(["sh", "-c", command], source, overlay: {HOME: home.display(), XDG_STATE_HOME: f"{home}/state"},
                             input: f"""{{"hook_event_name": "{event}"}}""", limit: 30s)?
  xsh_test.same_int(f"{label} exit", result.code, 0)?
  xsh_test.same(f"{label} stderr", result.err, "")?
  if !result.out.is_empty() {
    let keys = json.decode(result.out)?.require(Map[Any])?.keys()
    xsh_test.expect(keys == ["hookSpecificOutput"], f"{label}: unexpected keys {json.encode(keys)?}")?
  }
  Ok()
}

proc installed_hooks(harness: Str, config: Config, home: Path) -> Result[Unit, Error] {
  var found: List[Str] = []
  for {key, value} in config.hooks {
    match value.require(List[Any]) {
      Ok(groups) => {
        for entry in groups {
          for handler in json.get(entry, ["hooks"], []).require(List[Any])? {
            let command = json.get(handler, ["command"], "").require(Str)?
            if "agent-disk-pressure" not in command {
              continue
            }
            found += [key]
            xsh_test.same(f"{harness} {key} type", json.get(handler, ["type"], "").require(Str)?, "command")?
            xsh_test.same_int(f"{harness} {key} timeout", json.get(handler, ["timeout"], 0).require(Int)?, 5)?
            xsh_test.same(f"{harness} {key} async", json.get(handler, ["async"], "absent").require(Str)?, "absent")?
            if key.starts_with("PostTool") {
              let matcher = json.get(entry, ["matcher"], "").require(Str)?
              xsh_test.has(f"{harness} {key} matcher", matcher, "Bash")?
              xsh_test.has(f"{harness} {key} matcher", matcher, "Edit")?
            }
            handler_check(f"{harness} {key}", command, key, home)?
          }
        }
      }
      Err(_) => {}
    }
  }
  let expected = if harness == "claude" { ["SessionStart", "PostToolUse", "PostToolUseFailure"] } else { ["SessionStart", "PostToolUse"] }
  for name in expected {
    xsh_test.expect(name in found, f"{harness}: no {name} handler")?
  }
  for name in found {
    xsh_test.expect(name in expected, f"{harness}: unexpected {name} handler")?
  }
  let first = json.get(config.hooks["SessionStart"], [0, "hooks", 0, "command"], "").require(Str)?
  xsh_test.has(f"{harness} first hook", first, "agent-instructions.py")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  let state = fp"{root}/state"
  match name {
    "exact-threshold-and-no-state-or-external-commands-when-healthy" => {
      event_lines("threshold", adapt("threshold", state)?, ["none absent", "none absent", "none absent", "none absent", "notice"])
    }
    "available-not-root-reserved-blocks-and-writable-macos-boot-volume" => {
      event_lines("statvfs", adapt("statvfs", state)?,
                  ["darwin /System/Volumes/Data 1 True 36864", "linux / 1 True 36864", "ValueError"])
    }
    "cross-session-cooldown-recovery-and-clock-rollback" => {
      let steps = f"[[{low}, 10000], [{low - 1}, 10001], [1, 11799], [1, 11800], [{threshold}, 11801], [{low}, 11802], [{low}, 100]]"
      event_lines("cooldown", adapt("cooldown", state, steps)?, [
        "notice present present", "none present present", "none present present", "notice present present",
        "none absent present", "notice present present", "notice present present",
      ])
    }
    "fresh-sample-under-lock-prevents-stale-low-notice" => {
      event_lines("fresh", adapt("fresh", state)?, ["none", "absent"])
    }
    "corrupt-nonfinite-and-future-state-do-not-disable-notices" => {
      let nines = ["9" for _ in range(1000)].join("")
      let blanks = [" " for _ in range(4097)].join("")
      let raws = ["broken", "[]", """{"version":1,"notified_at":NaN}""", """{"version":1,"notified_at":Infinity}""",
                  """{"version":1,"notified_at":true}""", """{"version":1,"notified_at":99999999}""",
                  f"""{{"version":1,"notified_at":{nines}}}""", blanks]
      let seen = adapt("corrupt", state, json.encode(raws)?)?
      event_lines("corrupt", seen, ["notice" for _ in range(8)])
    }
    "hook-is-context-only-and-deduplicates-between-harness-events" => {
      let events = """[
        {"payload": {"hook_event_name": "SessionStart", "cwd": "/untrusted", "session_id": "one"}, "scoped": false},
        {"payload": {"hook_event_name": "PostToolUse", "session_id": "another"}, "scoped": false},
        {"payload": {"hook_event_name": "PostToolUseFailure", "session_id": "another"}, "scoped": false},
        {"payload": {"hook_event_name": "UserPromptSubmit", "session_id": "another"}, "scoped": false}
      ]"""
      let lines = hook_events(state, "low", events)?
      xsh_test.same_int("lines", lines.len(), 9)?
      xsh_test.same("keys", lines[1], "KEYS:hookSpecificOutput")?
      let first = lines[0]["OUT:".byte_len()..lines[0].byte_len()]
      let reply = json.decode(first)?.require(Reply)?
      xsh_test.same("event name", reply.hookSpecificOutput["hookEventName"], "SessionStart")?
      xsh_test.has("context", reply.hookSpecificOutput["additionalContext"], "strictly below 16 GiB")?
      xsh_test.lacks("untrusted path", first, "/untrusted")?
      for index in range(1, 4) {
        xsh_test.same(f"later event {index}", lines[index * 2], "OUT:")?
      }
      Ok()
    }
    "children-invalid-and-noneligible-events-do-not-consume-notice" => {
      let events = """[
        {"payload": null, "scoped": false}, {"payload": [], "scoped": false},
        {"payload": {"hook_event_name": "Stop"}, "scoped": false},
        {"payload": {"hook_event_name": "SubagentStart"}, "scoped": false},
        {"payload": {"hook_event_name": []}, "scoped": false},
        {"payload": {"hook_event_name": "PostToolUse", "agent_id": "child"}, "scoped": false},
        {"payload": {"hook_event_name": "SessionStart"}, "scoped": true}
      ]"""
      let lines = hook_events(state, "forbidden", events)?
      var expected: List[Str] = []
      for _ in range(7) {
        expected += ["OUT:", "KEYS:"]
      }
      event_lines("ineligible", lines, expected + ["STATE:absent"])
    }
    "unavailable-disk-or-failed-state-write-does-not-authorize-cleanup" => {
      event_lines("failure", adapt("failure", state)?, ["OUT:", "OUT:", "absent"])
    }
    "state-symlinks-are-not-read-or-overwritten" => {
      event_lines("symlink", adapt("symlink", state)?, ["OSError KEEP", "OSError KEEP"])
    }
    "state-fifos-are-rejected-without-waiting-for-a-writer" => {
      state.mkdir()?
      for pair in [Fifo(file: "notice.lock", available: low), Fifo(file: "notice.json", available: threshold)] {
        let node = fp"{state}/{pair.file}"
        fs.mkfifo(node, 0o600)?
        let result = xsh_test.exec([python.display(), "-I", "-S", "-c", fifo_fixture, tool.display(), state.display(), f"{pair.available}"], source, limit: 5s)?
        xsh_test.same_int(result.err, result.code, 2)?
        xsh_test.has("stderr", result.err, "unsafe disk pressure")?
        xsh_test.same("stdout", result.out, "")?
        node.unlink()?
      }
      Ok()
    }
    "documented-shell-fallback-preserves-work-exit-status-and-output" => {
      let wrapper = [line for line in fp"{source}/docs/agent-disk-pressure.md".read_text()?.lines() if line.starts_with("(work_status=0; work_command")][0]
      let executable = fp"{root}/agent-disk-pressure"
      xsh_test.write_exec(executable, "#!/bin/sh\nprintf \"notice-out\\n\"\nprintf \"notice-error\\n\" >&2\nexit \"$NOTIFY_STATUS\"\n")?
      let command = "work_command() { printf \"work-out\\n\"; printf \"work-error\\n\" >&2; return \"$WORK_STATUS\"; };\n"
      for errexit in ["", "set -e\n"] {
        for pair in [Statuses(work: 0, notify: 0), Statuses(work: 19, notify: 0), Statuses(work: 0, notify: 2), Statuses(work: 19, notify: 2)] {
          let result = xsh_test.exec(["sh", "-c", errexit + command + wrapper], source,
                                     overlay: {PATH: f"{root}:{env.get_or("PATH", "")?}", WORK_STATUS: f"{pair.work}", NOTIFY_STATUS: f"{pair.notify}"}, limit: 30s)?
          xsh_test.same_int(result.err, result.code, pair.work)?
          xsh_test.same("stdout", result.out, "work-out\nnotice-out\n")?
          xsh_test.same("stderr", result.err, "work-error\nnotice-error\n")?
        }
      }
      Ok()
    }
    "parallel-processes-emit-one-notice-and-lock-is-reusable" => {
      var children: List[ProcessHandle] = []
      defer {
        for child in children { child.cancel("KILL")? }
      }
      for index in range(8) {
        children += [spawn process.command_argv(python.display(), [python.display(), "-I", "-B", "-c", adapter, tool.display(), "notify-once", state.display(), "null"],
                                                stdin: p"/dev/null", stdout: fp"{root}/worker-{index}")?]
      }
      var pending = children
      for _ in range(children.len()) {
        let done = process.wait_timeout(pending, 60s)?
        guard let finished = done else { return Err(xsh_test.TestError.Failed("a notify worker never finished")) }
        xsh_test.same_int("worker exit", finished.status.exit_code()?, 0)?
        pending = [child for child in pending if child.pid != finished.pid]
      }
      var notices = 0
      for index in range(8) {
        if fp"{root}/worker-{index}".read_text()?.trim() == "notice" { notices += 1 }
      }
      xsh_test.same_int("notices", notices, 1)?
      event_lines("later notice", adapt("notify-once", state)?, ["none"])?
      event_lines("lock", adapt("lock", state)?, ["True"])
    }
    "status-has-no-state-and-preserves-exit-status-contract" => {
      event_lines("status", adapt("status", state)?, ["1 True", "0 False", "absent"])
    }
    "installed-hook-commands-run-without-touching-home-or-other-hooks" => {
      let home = fp"{root}/home with spaces"
      fp"{home}/.local/bin".mkdir(parents: true)?
      fp"{home}/.local/bin/agent-disk-pressure".symlink(to: tool)?
      let claude = json.decode(fp"{source}/dotfiles/base/.claude/settings.json".read_text()?)?.require(Config)?
      let codex = toml.decode(fp"{source}/dotfiles/base/.codex/config.toml".read_text()?)?.require(Config)?
      installed_hooks("claude", claude, home)?
      installed_hooks("codex", codex, home)
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "exact-threshold-and-no-state-or-external-commands-when-healthy",
  "available-not-root-reserved-blocks-and-writable-macos-boot-volume",
  "cross-session-cooldown-recovery-and-clock-rollback", "fresh-sample-under-lock-prevents-stale-low-notice",
  "corrupt-nonfinite-and-future-state-do-not-disable-notices", "hook-is-context-only-and-deduplicates-between-harness-events",
  "children-invalid-and-noneligible-events-do-not-consume-notice", "unavailable-disk-or-failed-state-write-does-not-authorize-cleanup",
  "state-symlinks-are-not-read-or-overwritten", "state-fifos-are-rejected-without-waiting-for-a-writer",
  "documented-shell-fallback-preserves-work-exit-status-and-output", "parallel-processes-emit-one-notice-and-lock-is-reusable",
  "status-has-no-state-and-preserves-exit-status-contract", "installed-hook-commands-run-without-touching-home-or-other-hooks",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
