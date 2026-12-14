use xsh_test

let source = p".".resolve()?
let script = Path(env.get_or("SPKILL_SCRIPT", f"{source}/dotfiles/base/.local/bin/spkill")?)
let pid = process.current_pid()?

pure marker(index: Int) -> Str {
  f"86400.{pid}{index:03}"
}

proc spkill(argv: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([script.display()] + argv, source, limit: 30s)
}

pure literal_marker(text: Str) -> Str {
  text.replace(".", with: "[.]")
}

proc spkill_in_shell(argv: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(["/bin/sh", "-c", "\"$0\" \"$@\"; echo \"shell survived $?\"", script.display()] + argv, source, limit: 30s)
}

proc visible(text: Str, child: ProcessHandle) -> Result[Unit, Error] {
  for _ in range(200) {
    let listed = spkill(["--list", literal_marker(text)])?
    return Ok() when listed.code == 0 and f"{child.pid} " in listed.out and f"sleep {text}" in listed.out
    time.sleep(50ms)?
  }
  Err(xsh_test.TestError.Failed("sleeper never became visible"))
}

proc sleeper(index: Int, ignored: List[Str] = []) -> Result[ProcessHandle, Error] {
  let child = xsh_test.hold(marker(index), ignored)?
  match visible(marker(index), child) {
    Ok(_) => Ok(child)
    Err(failure) => {
      child.cancel("KILL")?
      Err(failure)
    }
  }
}

proc signals_match_and_spares_the_shell() -> Result[Unit, Error] {
  let target = sleeper(1)?
  defer { target.cancel("KILL")? }
  let shell = spkill_in_shell(["--wait", "10", literal_marker(marker(1))])?
  xsh_test.same("shell", shell.out.trim(), "shell survived 0")?
  xsh_test.killed_by("target", xsh_test.reaped([target], 10s)?, 15)?
  xsh_test.has("stderr", shell.err, f"sent SIGTERM to {target.pid} ")
}

proc list_is_a_self_safe_pgrep() -> Result[Unit, Error] {
  let target = sleeper(2)?
  defer { target.cancel("KILL")? }
  let listed = spkill(["--list", literal_marker(marker(2))])?
  xsh_test.same_int("list exit", listed.code, 0)?
  let firsts = [line.fields()[0] for line in listed.out.lines()]
  xsh_test.expect(firsts == [f"{target.pid}"], f"listed pids: {json.encode(firsts)?}")?
  xsh_test.running("--list must not signal", target)?
  let absent = spkill(["--list", f"{literal_marker(marker(2))}-absent"])?
  xsh_test.same_int("absent exit", absent.code, 1)?
  xsh_test.same("absent output", absent.out, "")
}

proc named_and_numbered_signals() -> Result[Unit, Error] {
  let first = sleeper(3)?
  defer { first.cancel("KILL")? }
  xsh_test.same_int("-KILL", spkill(["-KILL", "--wait", "10", literal_marker(marker(3))])?.code, 0)?
  xsh_test.killed_by("first", xsh_test.reaped([first], 10s)?, 9)?
  let second = sleeper(4)?
  defer { second.cancel("KILL")? }
  xsh_test.same_int("-s 2", spkill(["-s", "2", "--wait", "10", literal_marker(marker(4))])?.code, 0)?
  xsh_test.killed_by("second", xsh_test.reaped([second], 10s)?, 2)
}

proc wait_times_out_on_an_ignored_signal() -> Result[Unit, Error] {
  let child = sleeper(5, ["USR1"])?
  defer { child.cancel("KILL")? }
  let result = spkill(["-USR1", "--wait", "0.5", literal_marker(marker(5))])?
  xsh_test.same_int("exit", result.code, 3)?
  xsh_test.has("stderr", result.err, "still running")?
  xsh_test.running("ignored signal", child)
}

proc interrupt_during_wait_dies_by_sigint() -> Result[Unit, Error] {
  let target = sleeper(7, ["TERM"])?
  defer { target.cancel("KILL")? }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let log = fp"{scratch.host_path()?}/stderr"
  let waiter = spawn process.command_argv(script.display(), [script.display(), "--wait", "30", literal_marker(marker(7))], cwd: source,
                                          stdin: p"/dev/null", stdout: p"/dev/null", stderr: log)?
  defer { waiter.cancel("KILL")? }
  var sent = false
  for _ in range(200) {
    if log.exists()? and f"sent SIGTERM to {target.pid} " in log.read_text()? {
      sent = true
      break
    }
    time.sleep(50ms)?
  }
  xsh_test.expect(sent, "spkill never reached the wait")?
  xsh_test.send_signal(waiter.pid, "INT")?
  xsh_test.killed_by("spkill", xsh_test.reaped([waiter], 10s)?, 2)?
  xsh_test.has("notice", log.read_text()?, "interrupted; signals already sent stay sent")?
  xsh_test.running("ignored TERM", target)
}

proc no_match_exits_one() -> Result[Unit, Error] {
  xsh_test.same_int("exit", spkill([f"{literal_marker(marker(6))}-nothing"])?.code, 1)
}

proc refuses_unsafe_patterns_and_bad_usage() -> Result[Unit, Error] {
  for argv in [[""], [" "], [".*"], ["a|"], ["-NOPE", "x"], ["--wait", "soon", "x"], ["x", "y"], ["("]] {
    let result = spkill(argv)?
    xsh_test.same_int(f"exit for {json.encode(argv)?}", result.code, 2)?
    xsh_test.has(f"usage for {json.encode(argv)?}", result.err, "usage: spkill")?
  }
  Ok()
}

proc refuses_many_matches_without_flag() -> Result[Unit, Error] {
  let base = marker(900)
  var procs: List[ProcessHandle] = []
  defer {
    for child in procs { child.cancel("KILL")? }
  }
  for index in range(21) {
    let duration = f"{base}{index:02}"
    let child = xsh_test.hold(duration)?
    procs += [child]
    visible(duration, child)?
  }
  let refused = spkill([literal_marker(base)])?
  xsh_test.same_int("refused exit", refused.code, 2)?
  xsh_test.has("refused stderr", refused.err, "21 processes match")?
  for child in procs {
    xsh_test.running("not signaled", child)?
  }
  xsh_test.same_int("--many", spkill(["--many", "--wait", "10", literal_marker(base)])?.code, 0)?
  for child in procs {
    xsh_test.killed_by("many", xsh_test.reaped([child], 10s)?, 15)?
  }
  Ok()
}

proc help() -> Result[Unit, Error] {
  let result = spkill(["--help"])?
  xsh_test.same_int("exit", result.code, 0)?
  xsh_test.has("matching rule", result.out, "never matches itself or any of its")?
  xsh_test.has("maintainer", result.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "signals-match-and-spares-the-shell" => signals_match_and_spares_the_shell()
    "list-is-a-self-safe-pgrep" => list_is_a_self_safe_pgrep()
    "named-and-numbered-signals" => named_and_numbered_signals()
    "wait-times-out-on-an-ignored-signal" => wait_times_out_on_an_ignored_signal()
    "interrupt-during-wait-dies-by-sigint" => interrupt_during_wait_dies_by_sigint()
    "no-match-exits-one" => no_match_exits_one()
    "refuses-unsafe-patterns-and-bad-usage" => refuses_unsafe_patterns_and_bad_usage()
    "refuses-many-matches-without-flag" => refuses_many_matches_without_flag()
    "help" => help()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else { [
  "signals-match-and-spares-the-shell", "list-is-a-self-safe-pgrep", "named-and-numbered-signals",
  "wait-times-out-on-an-ignored-signal", "interrupt-during-wait-dies-by-sigint", "no-match-exits-one", "refuses-unsafe-patterns-and-bad-usage",
  "refuses-many-matches-without-flag", "help",
] }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
