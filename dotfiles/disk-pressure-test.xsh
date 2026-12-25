use xsh_test

type Config = {hooks: Map[Any]}
type Reply = {hookSpecificOutput: Map[Str]}

let source = p".".resolve()?
let tool = fp"{source}/dotfiles/base/.local/bin/agent-disk-pressure"
let xsh = applet.current_exe()?
let module_path = fp"{source}/tools/agent-disk-pressure/src"
let adapter_file = fp"{source}/tools/agent-disk-pressure/src/agent-disk-pressure.xsh"
let adapter = r"""
use agent_disk_pressure

const T = agent_disk_pressure.THRESHOLD_BYTES
const LOW = T - 1
const TOTAL = 2199023255552

pure sample(available: Int, total: Int = TOTAL) -> agent_disk_pressure.Sample {
  agent_disk_pressure.Sample(path: "/", available: available, total: total)
}

pure word(found: Str?) -> Str {
  if found == null { "none" } else { "notice" }
}

proc present(path: Path) -> Str {
  if fs.stat(path, follow_symlinks: false) is Ok(_) { "present" } else { "absent" }
}

let mode = args[0]
let directory = Path(args[1])
let data = json.decode(args[2])?

proc notify(available: Int, now: Float = 10000.0, total: Int = TOTAL) -> Result[Str?, Error] {
  agent_disk_pressure.notification(directory, agent_disk_pressure.Fixed(sample(available, total)), now, false)
}

proc fixed_hook(available: Int, event: Any, scoped: Bool) -> Str {
  let raw = bytes.from_text(json.encode(event) ?? "")
  agent_disk_pressure.hook_output(raw, directory, agent_disk_pressure.Fixed(sample(available)), 10000.0, scoped)
}

match mode {
  "threshold" => {
    for pair in [[T, TOTAL], [T + 1, TOTAL], [T, T], [TOTAL, TOTAL]] {
      print f"{word(notify(pair[0], 10000.0, pair[1])?)} {present(directory)}"
    }
    print word(notify(LOW, 10000.0, LOW + 1)?)
  }
  "counters" => {
    for darwin in [true, false] {
      let reading = agent_disk_pressure.sample_from(agent_disk_pressure.volume(darwin), 4096, 100, 9)?
      print f"{reading.path} {agent_disk_pressure.low(reading)} {reading.available}"
    }
    for counters in [[100, 4096, 0, 0], [100, 0, 100, 5], [100, 4096, 100, 101], [100, 4096, 100, -1]] {
      match agent_disk_pressure.sample_from("/", counters[1], counters[2], counters[3]) {
        Ok(reading) => print f"ok {reading.available}"
        Err(failure) => print f"error {failure.message}"
      }
    }
  }
  "cooldown" => {
    for step in data.require(List[Any])? {
      let pair = step.require(List[Any])?
      let found = notify(pair[0].require(Int)?, pair[1].require(Int)?.float())?
      print f"{word(found)} {present(fp"{directory}/notice.json")} {present(fp"{directory}/notice.lock")}"
    }
  }
  "fresh" => {
    let found = agent_disk_pressure.notification(directory, agent_disk_pressure.Falling(sample(LOW), sample(T)), 10000.0, false)?
    print word(found)
    print present(fp"{directory}/notice.json")
  }
  "corrupt" => {
    directory.mkdir()?
    for raw in data.require(List[Any])? {
      fp"{directory}/notice.json".write(raw.require(Str)?)?
      print word(notify(9)?)
    }
  }
  "bom" => {
    directory.mkdir()?
    fp"{directory}/notice.json".write("\u{FEFF}{\"version\": 1, \"notified_at\": 9999}")?
    print word(notify(9)?)
  }
  "hook" => {
    for item in data.require(List[Any])? {
      let fields = item.require(Map[Any])?
      let output = fixed_hook(LOW, fields["payload"], fields["scoped"].require(Bool)?)
      print f"OUT:{output.trim()}"
      print f"KEYS:{if output == "" { "" } else { json.decode(output)?.require(Map[Any])?.keys().join(",") }}"
    }
    print f"STATE:{present(directory)}"
  }
  "failure" => {
    let broken = agent_disk_pressure.hook_output(bytes.from_text("{\"hook_event_name\": \"PostToolUse\"}"), directory,
                                                 agent_disk_pressure.Unavailable, 10000.0, false)
    print f"OUT:{broken.trim()}"
    print present(directory)
  }
  "unsaved" => {
    print f"OUT:{fixed_hook(LOW, {hook_event_name: "PostToolUse"}, false).trim()}"
    print present(fp"{directory}/notice.json")
  }
  "unsafe" => {
    match notify(9) {
      Ok(found) => print f"ok {word(found)}"
      Err(failure) => print f"error {failure.message}"
    }
  }
  "once" => {
    print word(notify(LOW)?)
  }
  "status" => {
    for available in [LOW, T] {
      let code = agent_disk_pressure.run_status(agent_disk_pressure.Fixed(sample(available)))?
      print f"code {code}"
    }
    print present(directory)
  }
  else => { exit 3 }
}
"""
let threshold = 16 * 1073741824
let low = threshold - 1

type Fifo = {file: Str, available: Int}
type Statuses = {work: Int, notify: Int}

proc adapt(mode: Str, directory: Path, data: Str = "null") -> Result[List[Str], Error] {
  let result = xsh_test.exec([xsh.display(), fp"{directory.parent()}/adapter.xsh".display(), mode, directory.display(), data], source,
                             overlay: {XSH_MODULE_PATH: module_path.display()}, limit: 60s)?
  xsh_test.same_int(f"{mode} {result.err}", result.code, 0)?
  Ok(result.out.lines())
}

proc event_lines(label: Str, lines: List[Str], expected: List[Str]) -> Result[Unit, Error] {
  xsh_test.expect(lines == expected, f"{label}: expected {json.encode(expected)?}, got {json.encode(lines)?}")
}

proc hook_events(directory: Path, events: Str) -> Result[List[Str], Error] {
  adapt("hook", directory, events)
}

proc handler_check(label: Str, command: Str, event: Str, home: Path) -> Result[Unit, Error] {
  let result = xsh_test.exec(["sh", "-c", command], source, overlay: {HOME: home.display(), XDG_STATE_HOME: f"{home}/state"},
                             input: f"""{{"hook_event_name": "{event}"}}""", limit: 30s)?
  xsh_test.same_int(f"{label} exit {result.err}", result.code, 0)?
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
            xsh_test.lacks(f"{harness} {key} command", command, "python")?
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
  xsh_test.has(f"{harness} first hook", first, "agent-instructions")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  let state = fp"{root}/state"
  fp"{root}/adapter.xsh".write(adapter)?
  match name {
    "exact-threshold-and-no-state-or-external-commands-when-healthy" => {
      event_lines("threshold", adapt("threshold", state)?, ["none absent", "none absent", "none absent", "none absent", "notice"])
    }
    "available-not-root-reserved-blocks-and-writable-macos-boot-volume" => {
      event_lines("counters", adapt("counters", state)?, [
        "/System/Volumes/Data true 36864", "/ true 36864", "error invalid system disk counters", "error invalid system disk counters",
        "error invalid system disk counters", "ok 0",
      ])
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
                  f"""{{"version":1,"notified_at":{nines}}}""", blanks, """{"version":2,"notified_at":10000}""",
                  """{"version":1,"notified_at":-5}""", """{"version":1}"""]
      let seen = adapt("corrupt", state, json.encode(raws)?)?
      event_lines("corrupt", seen, ["notice" for _ in range(raws.len())])
    }
    "a-byte-order-mark-does-not-hide-state" => {
      event_lines("bom", adapt("bom", state)?, ["none"])
    }
    "hook-is-context-only-and-deduplicates-between-harness-events" => {
      let events = """[
        {"payload": {"hook_event_name": "SessionStart", "cwd": "/untrusted", "session_id": "one"}, "scoped": false},
        {"payload": {"hook_event_name": "PostToolUse", "session_id": "another"}, "scoped": false},
        {"payload": {"hook_event_name": "PostToolUseFailure", "session_id": "another"}, "scoped": false},
        {"payload": {"hook_event_name": "UserPromptSubmit", "session_id": "another"}, "scoped": false}
      ]"""
      let lines = hook_events(state, events)?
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
      let lines = hook_events(state, events)?
      var expected: List[Str] = []
      for _ in range(7) {
        expected += ["OUT:", "KEYS:"]
      }
      event_lines("ineligible", lines, expected + ["STATE:absent"])
    }
    "unavailable-disk-or-failed-state-write-does-not-authorize-cleanup" => {
      event_lines("failure", adapt("failure", state)?, ["OUT:", "absent"])?
      if user.current()?.uid == 0 { return Ok() }
      fp"{root}/readonly".mkdir()?
      fp"{root}/readonly/notice.lock".write("", 0o600)?
      fp"{root}/readonly".chmod(0o500)?
      defer { fp"{root}/readonly".chmod(0o700)? }
      event_lines("unsaved", adapt("unsaved", fp"{root}/readonly")?, ["OUT:", "absent"])
    }
    "state-symlinks-are-not-read-or-overwritten" => {
      state.mkdir()?
      state.chmod(0o700)?
      let sentinel = fp"{root}/keep"
      sentinel.write("KEEP")?
      for file in ["notice.lock", "notice.json"] {
        let link = fp"{state}/{file}"
        link.symlink(to: sentinel)?
        let seen = adapt("unsafe", state)?
        xsh_test.same_int(f"{file} lines", seen.len(), 1)?
        xsh_test.has(file, seen[0], "error")?
        xsh_test.same(f"{file} target", sentinel.read_text()?, "KEEP")?
        link.unlink()?
      }
      Ok()
    }
    "state-fifos-are-rejected-without-waiting-for-a-writer" => {
      state.mkdir()?
      state.chmod(0o700)?
      for pair in [Fifo(file: "notice.lock", available: low), Fifo(file: "notice.json", available: threshold)] {
        let node = fp"{state}/{pair.file}"
        fs.mkfifo(node, 0o600)?
        let result = xsh_test.exec([xsh.display(), fp"{root}/adapter.xsh".display(), "unsafe", state.display(), "null"], source,
                                   overlay: {XSH_MODULE_PATH: module_path.display()}, limit: 5s)?
        xsh_test.same_int(result.err, result.code, 0)?
        xsh_test.has("stdout", result.out, "error unsafe disk pressure")?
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
      let overlay: Map[Str] = {XSH_MODULE_PATH: module_path.display(), PATH: env.get_or("PATH", "")?, HOME: root.display()}
      let environment = {key: bytes.from_text(value) for {key, value} in overlay}
      for index in range(8) {
        let argv = [xsh.display(), fp"{root}/adapter.xsh".display(), "once", state.display(), "null"]
        children += [spawn process.command_argv(xsh.display(), argv, env: environment, stdin: p"/dev/null", stdout: fp"{root}/worker-{index}", stderr: fp"{root}/worker-err-{index}")?]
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
      event_lines("later notice", adapt("once", state)?, ["none"])?
      fp"{state}/notice.json".remove()?
      event_lines("lock", adapt("once", state)?, ["notice"])
    }
    "status-has-no-state-and-preserves-exit-status-contract" => {
      let lines = adapt("status", state)?
      xsh_test.same_int("lines", lines.len(), 5)?
      xsh_test.same("low code", lines[1], "code 1")?
      xsh_test.same("healthy code", lines[3], "code 0")?
      xsh_test.same("state", lines[4], "absent")?
      let reading = json.decode(lines[0])?.require(Map[Any])?
      xsh_test.same("low flag", json.encode(reading["below_threshold"])?, "true")?
      xsh_test.same("threshold", json.encode(reading["threshold_bytes"])?, f"{threshold}")?
      xsh_test.same("keys", reading.keys().join(","), "available_bytes,below_threshold,free_percent,path,threshold_bytes,total_bytes")?
      xsh_test.same("healthy flag", json.encode(json.decode(lines[2])?.require(Map[Any])?["below_threshold"])?, "false")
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
    "command-line-help-usage-and-the-real-disk" => {
      let overlay = {HOME: root, XDG_STATE_HOME: state.display()}
      let help = xsh_test.exec(["sh", tool.display(), "--help"], source, overlay: {HOME: root.display(), XDG_STATE_HOME: state.display()})?
      xsh_test.same_int(help.err, help.code, 0)?
      for needle in ["usage: agent-disk-pressure [-h] [{status,notify,hook}]", "Examples:", "Maintained by Joshua Li: https://github.com/joshuarli/usr", "agent-disk-pressure hook < event.json"] {
        xsh_test.has("help", help.out, needle)?
      }
      let bare = xsh_test.exec(["sh", tool.display()], source, overlay: {HOME: root.display(), XDG_STATE_HOME: state.display()})?
      xsh_test.same_int("bare status", bare.code, 0)?
      xsh_test.same("bare help", bare.out, help.out)?
      let bogus = xsh_test.exec(["sh", tool.display(), "bogus"], source, overlay: {HOME: root.display(), XDG_STATE_HOME: state.display()})?
      xsh_test.same_int("bogus status", bogus.code, 2)?
      xsh_test.has("bogus stderr", bogus.err, "invalid choice: 'bogus' (choose from 'status', 'notify', 'hook')")?
      let extra = xsh_test.exec(["sh", tool.display(), "status", "more"], source, overlay: {HOME: root.display(), XDG_STATE_HOME: state.display()})?
      xsh_test.same_int("extra status", extra.code, 2)?
      xsh_test.has("extra stderr", extra.err, "unrecognized arguments: more")?
      let status = xsh_test.exec(["sh", tool.display(), "status"], source, overlay: {HOME: root.display(), XDG_STATE_HOME: state.display()})?
      xsh_test.expect(status.code == 0 or status.code == 1, f"status exited {status.code}: {status.err}")?
      let reading = json.decode(status.out)?.require(Map[Any])?
      xsh_test.same("real path", json.encode(reading["path"])?, if system.uname()?.sysname == "Darwin" { "\"/System/Volumes/Data\"" } else { "\"/\"" })?
      let hook = xsh_test.exec(["sh", tool.display(), "hook"], source, input: "not json", overlay: {HOME: root.display(), XDG_STATE_HOME: state.display()})?
      xsh_test.same_int("hook status", hook.code, 0)?
      xsh_test.same("hook stdout", hook.out, "")?
      xsh_test.same("hook stderr", hook.err, "")
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "exact-threshold-and-no-state-or-external-commands-when-healthy",
  "available-not-root-reserved-blocks-and-writable-macos-boot-volume",
  "cross-session-cooldown-recovery-and-clock-rollback", "fresh-sample-under-lock-prevents-stale-low-notice",
  "corrupt-nonfinite-and-future-state-do-not-disable-notices", "a-byte-order-mark-does-not-hide-state", "hook-is-context-only-and-deduplicates-between-harness-events",
  "children-invalid-and-noneligible-events-do-not-consume-notice", "unavailable-disk-or-failed-state-write-does-not-authorize-cleanup",
  "state-symlinks-are-not-read-or-overwritten", "state-fifos-are-rejected-without-waiting-for-a-writer",
  "documented-shell-fallback-preserves-work-exit-status-and-output", "parallel-processes-emit-one-notice-and-lock-is-reusable",
  "status-has-no-state-and-preserves-exit-status-contract", "installed-hook-commands-run-without-touching-home-or-other-hooks",
  "command-line-help-usage-and-the-real-disk",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
