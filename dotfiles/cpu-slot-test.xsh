use xsh_test

type Setup = {dir: Path, state: Str}
type UsageCase = {args: List[Str], usage: Str, message: Str}

let source = p".".resolve()?
let tool = fp"{source}/dotfiles/linux/.local/bin/cpu-slot"
const WAIT_FOR = "echo \"$CPU_SLOT_CPUS\"; while [ ! -e \"$1\" ]; do sleep 0.05; done"
const GRANTED = "sed -n 's/^Cpus_allowed_list:[[:space:]]*//p' /proc/self/status; echo \"$CPU_SLOT_CPUS $CPU_SLOT_COUNT\""
let pool = 4

pure slot_env(setup: Setup) -> List[Str] {
  ["/usr/bin/env", f"XDG_STATE_HOME={setup.state}", f"CPU_SLOT_TOTAL={pool}", "CPU_SLOT_RESERVE=0"]
}

proc supported() -> Result[Bool, Error] {
  let kernel = xsh_test.exec(["uname", "-s"], source)?
  return Ok(false) when kernel.out.trim() != "Linux"
  let cpus = xsh_test.exec(["nproc"], source)?
  let count = cpus.out.trim().parse_int() ?? 0
  Ok(cpus.code == 0 and count >= pool)
}

proc slot(setup: Setup, args: List[Str], limit: Duration = 60s) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(slot_env(setup) + [tool.display()] + args, source, limit: limit)
}

proc start(setup: Setup, args: List[Str], stdout: Path) -> Result[ProcessHandle, Error] {
  let argv = slot_env(setup) + [tool.display()] + args
  Ok(spawn process.command_argv(argv[0], argv, cwd: source, stdin: p"/dev/null", stdout: stdout, stderr: p"/dev/null")?)
}

proc first_line(output: Path) -> Result[Str, Error] {
  for _ in range(400) {
    if output.exists()? {
      let text = output.read_text()?
      return Ok(text.split("\n")[0].trim()) when "\n" in text
    }
    time.sleep(50ms)?
  }
  Err(xsh_test.TestError.Failed(f"{output} never received a line"))
}

proc alive(pid: Int) -> Result[Bool, Error] {
  let stat = fp"/proc/{pid}/stat"
  return Ok(false) when !stat.exists()?
  let parts = stat.read_text()?.split(")")
  Ok(parts[parts.len() - 1].trim().split(" ")[0] != "Z")
}

proc gone(label: Str, pid: Int) -> Result[Unit, Error] {
  for _ in range(400) {
    return Ok() when !alive(pid)?
    time.sleep(50ms)?
  }
  Err(xsh_test.TestError.Failed(f"{label} {pid} survived"))
}

proc pid_from(location: Path) -> Result[Int, Error] {
  for _ in range(400) {
    if location.exists()? {
      let text = location.read_text()?.trim()
      return Ok(text.parse_int() ?? 0) when !text.is_empty()
    }
    time.sleep(50ms)?
  }
  Err(xsh_test.TestError.Failed(f"{location} never received a process identifier"))
}

proc held(setup: Setup) -> Result[List[Any], Error] {
  let result = slot(setup, ["status", "--json"])?
  xsh_test.same_int(result.err, result.code, 0)?
  let report = json.decode(result.out)?
  Ok([row for row in json.get(report, ["cpus"], []).require(List[Any])? if json.get(row, ["held"], false).require(Bool)?])
}

proc labels(rows: List[Any]) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for row in rows {
    found = found + [json.get(row, ["label"], "").require(Str)?]
  }
  Ok(found)
}

proc exits(label: Str, child: ProcessHandle, code: Int) -> Result[Unit, Error] {
  let status = xsh_test.reaped([child], 20s)?
  xsh_test.same_int(label, status.exit_code()?, code)
}

proc command_runs_on_exactly_the_granted_cpus(setup: Setup) -> Result[Unit, Error] {
  let result = slot(setup, ["run", "--cpus", "2", "--", "sh", "-c", GRANTED])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.expect(result.out.trim().lines() == ["0-1", "0,1 2"], f"unexpected output {json.encode(result.out)?}")
}

proc concurrent_jobs_get_disjoint_cpus_and_a_third_waits(setup: Setup) -> Result[Unit, Error] {
  let marker = fp"{setup.dir}/release"
  let first_out = fp"{setup.dir}/first.out"
  let second_out = fp"{setup.dir}/second.out"
  let first = start(setup, ["run", "--cpus", "2", "--name", "first", "--", "sh", "-c", WAIT_FOR, "sh", marker.display()], first_out)?
  defer { first.cancel("KILL") }
  let second = start(setup, ["run", "--cpus", "2", "--name", "second", "--", "sh", "-c", WAIT_FOR, "sh", marker.display()], second_out)?
  defer { second.cancel("KILL") }
  let cpus_first = first_line(first_out)?.split(",")
  let cpus_second = first_line(second_out)?.split(",")
  xsh_test.same_int("first cpus", cpus_first.len(), 2)?
  xsh_test.same_int("second cpus", cpus_second.len(), 2)?
  xsh_test.expect([number for number in cpus_first if number in cpus_second].len() == 0, "the jobs share a CPU")?
  let rows = labels(held(setup)?)?
  xsh_test.same_int("holders", rows.len(), 4)?
  xsh_test.same_int("first holds", [row for row in rows if row == "first"].len(), 2)?
  xsh_test.same_int("second holds", [row for row in rows if row == "second"].len(), 2)?
  let started = fp"{setup.dir}/third-started"
  let third = start(setup, ["run", "--cpus", "1", "--", "sh", "-c", ": > \"$1\"", "sh", started.display()], fp"{setup.dir}/third.out")?
  defer { third.cancel("KILL") }
  time.sleep(1s)?
  xsh_test.expect(!started.exists()?, "the third job ran while the pool was full")?
  xsh_test.running("third", third)?
  marker.write("")?
  exits("first", first, 0)?
  exits("second", second, 0)?
  exits("third", third, 0)?
  xsh_test.expect(started.exists()?, "the third job never ran")?
  xsh_test.same_int("held", held(setup)?.len(), 0)
}

proc timeout_ends_the_whole_process_group(setup: Setup) -> Result[Unit, Error] {
  let pidfile = fp"{setup.dir}/grandchild"
  let result = slot(setup, ["run", "--cpus", "1", "--timeout", "1", "--grace", "1", "--", "sh", "-c", f"sleep 300 & echo $! > {pidfile}; wait"])?
  xsh_test.same_int(result.err, result.code, 124)?
  xsh_test.has("stderr", result.err, "timed out")?
  gone("grandchild", pid_from(pidfile)?)?
  xsh_test.same_int("held", held(setup)?.len(), 0)
}

proc background_processes_end_when_the_command_exits(setup: Setup) -> Result[Unit, Error] {
  let pidfile = fp"{setup.dir}/background"
  let result = slot(setup, ["run", "--cpus", "1", "--grace", "1", "--", "sh", "-c", f"sleep 300 & echo $! > {pidfile}"])?
  xsh_test.same_int(result.err, result.code, 0)?
  gone("background", pid_from(pidfile)?)
}

proc sigterm_to_cpu_slot_ends_the_group(setup: Setup) -> Result[Unit, Error] {
  let pidfile = fp"{setup.dir}/child"
  let running = start(setup, ["run", "--cpus", "1", "--grace", "1", "--", "sh", "-c", f"sleep 300 & echo $! > {pidfile}; wait"], fp"{setup.dir}/slot.out")?
  defer { running.cancel("KILL") }
  let grandchild = pid_from(pidfile)?
  xsh_test.send_signal(running.pid, "TERM")?
  exits("slot", running, 143)?
  gone("grandchild", grandchild)?
  xsh_test.same_int("held", held(setup)?.len(), 0)
}

proc exit_status_passes_through(setup: Setup) -> Result[Unit, Error] {
  xsh_test.same_int("status", slot(setup, ["run", "--cpus", "1", "--", "sh", "-c", "exit 7"])?.code, 7)
}

proc request_larger_than_the_pool_is_a_usage_error(setup: Setup) -> Result[Unit, Error] {
  let result = slot(setup, ["run", "--cpus", f"{pool + 1}", "--", "true"], limit: 10s)?
  xsh_test.same_int("status", result.code, 2)?
  xsh_test.has("stderr", result.err, "exceeds the pool")
}

proc status_lists_holders_and_ignores_stale_metadata(setup: Setup) -> Result[Unit, Error] {
  let state = fp"{setup.dir}/state/cpu-slot"
  state.mkdir(parents: true)?
  fp"{state}/cpu-3.lock".write("")?
  fp"{state}/cpu-3.json".write("{\"pid\": 1, \"label\": \"stale\", \"since\": 0}")?
  let release = fp"{setup.dir}/go"
  let script = "echo up; while [ ! -e \"$1\" ]; do sleep 0.05; done"
  let output = fp"{setup.dir}/holder.out"
  let holder = start(setup, ["run", "--cpus", "1", "--name", "holder", "--", "sh", "-c", script, "sh", release.display()], output)?
  defer { holder.cancel("KILL") }
  xsh_test.same("holder", first_line(output)?, "up")?
  let rows = held(setup)?
  xsh_test.same_int("holders", rows.len(), 1)?
  xsh_test.same_int("cpu", json.get(rows[0], ["cpu"], -1).require(Int)?, 0)?
  xsh_test.same("label", json.get(rows[0], ["label"], "").require(Str)?, "holder")?
  xsh_test.same_int("pid", json.get(rows[0], ["pid"], -1).require(Int)?, holder.pid)?
  let text = slot(setup, ["status"])?.out
  xsh_test.has("status", text, "1 held")?
  xsh_test.has("status", text, "holder")?
  release.write("")?
  exits("holder", holder, 0)
}

proc usage_errors_exit_two_with_the_matching_usage(setup: Setup) -> Result[Unit, Error] {
  let root = "usage: cpu-slot [-h] {run,status} ..."
  let run_usage = "usage: cpu-slot run [-h] --cpus CPUS"
  let status_usage = "usage: cpu-slot status [-h] [--json] [--reserve RESERVE]"
  let cases = [
    UsageCase(args: ["run"], usage: run_usage, message: "cpu-slot run: error: the following arguments are required: --cpus"),
    UsageCase(args: ["run", "--cpus", "x", "--", "true"], usage: run_usage, message: "cpu-slot run: error: argument --cpus: expected a whole number, got 'x'"),
    UsageCase(args: ["run", "--cpus", "-1", "--", "true"], usage: run_usage, message: "got '-1'"),
    UsageCase(args: ["run", "--cpus"], usage: run_usage, message: "argument --cpus: expected one argument"),
    UsageCase(args: ["run", "--cpus", "1", "--timeout", "abc", "--", "true"], usage: run_usage, message: "argument --timeout: invalid duration 'abc': use a number with an optional s, m or h suffix"),
    UsageCase(args: ["run", "--cpus", "1", "--grace", "5x", "--", "true"], usage: run_usage, message: "argument --grace: invalid duration '5x'"),
    UsageCase(args: ["run", "--cpus", "1", "--bogus", "true"], usage: root, message: "cpu-slot: error: unrecognized arguments: --bogus"),
    UsageCase(args: ["status", "--reserve", "y"], usage: status_usage, message: "cpu-slot status: error: argument --reserve: expected a whole number, got 'y'"),
    UsageCase(args: ["status", "extra"], usage: root, message: "cpu-slot: error: unrecognized arguments: extra"),
    UsageCase(args: ["bogus"], usage: root, message: "argument {run,status}: invalid choice: 'bogus' (choose from 'run', 'status')"),
  ]
  for found in cases {
    let result = slot(setup, found.args, limit: 10s)?
    xsh_test.same_int(found.message, result.code, 2)?
    xsh_test.has("stderr", result.err, found.usage)?
    xsh_test.has("stderr", result.err, found.message)?
    xsh_test.same("stdout", result.out, "")?
  }
  Ok()
}

proc help_goes_to_stdout_and_exits_zero(setup: Setup) -> Result[Unit, Error] {
  for args in [[], ["-h"], ["--help"], ["--he"]] {
    let result = slot(setup, args, limit: 10s)?
    xsh_test.same_int(result.err, result.code, 0)?
    xsh_test.has("stdout", result.out, "usage: cpu-slot [-h] {run,status} ...")?
    xsh_test.has("stdout", result.out, "cpu-slot run --cpus 4 -- lake build")?
    xsh_test.has("maintainer", result.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr\n")?
    xsh_test.same("stderr", result.err, "")?
  }
  let run_help = slot(setup, ["run", "-h"], limit: 10s)?
  xsh_test.same_int(run_help.err, run_help.code, 0)?
  xsh_test.has("run help", run_help.out, "--cpus CPUS        number of CPUs to reserve")?
  let status_help = slot(setup, ["status", "--json", "-h"], limit: 10s)?
  xsh_test.same_int(status_help.err, status_help.code, 0)?
  xsh_test.has("status help", status_help.out, "usage: cpu-slot status [-h] [--json] [--reserve RESERVE]")
}

proc missing_command_is_a_usage_error(setup: Setup) -> Result[Unit, Error] {
  for args in [["run", "--cpus", "1"], ["run", "--cpus", "1", "--"]] {
    let result = slot(setup, args, limit: 10s)?
    xsh_test.same_int(result.err, result.code, 2)?
    xsh_test.same("stderr", result.err.trim(), "cpu-slot: expected a command after --")?
  }
  Ok()
}

proc other_hosts_refuse_to_run(setup: Setup) -> Result[Unit, Error] {
  let result = slot(setup, ["run", "--cpus", "1", "--", "true"], limit: 10s)?
  xsh_test.same_int(result.err, result.code, 2)?
  xsh_test.same("stderr", result.err.trim(), "cpu-slot: cpu-slot needs Linux sched_setaffinity")
}

proc unknown_command_exits_127_and_frees_the_cpus(setup: Setup) -> Result[Unit, Error] {
  let result = slot(setup, ["run", "--cpus", "1", "--", "cpu-slot-no-such-command"], limit: 10s)?
  xsh_test.same_int(result.err, result.code, 127)?
  xsh_test.has("stderr", result.err, "cpu-slot: cannot run cpu-slot-no-such-command: No such file or directory")?
  xsh_test.same_int("held", held(setup)?.len(), 0)
}

proc signal_death_exits_128_plus_the_signal(setup: Setup) -> Result[Unit, Error] {
  xsh_test.same_int("KILL", slot(setup, ["run", "--cpus", "1", "--", "sh", "-c", "kill -KILL $$"])?.code, 137)?
  xsh_test.same_int("TERM", slot(setup, ["run", "--cpus", "1", "--", "sh", "-c", "kill -TERM $$"])?.code, 143)
}

proc child_does_not_inherit_the_lock_descriptors(setup: Setup) -> Result[Unit, Error] {
  let script = "for entry in /proc/$$/fd/*; do readlink \"$entry\"; done; :"
  let result = slot(setup, ["run", "--cpus", "1", "--", "sh", "-c", script])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.expect(!("cpu-slot" in result.out), f"the command holds a state file: {result.out}")
}

proc status_json_lists_the_whole_pool(setup: Setup) -> Result[Unit, Error] {
  let result = slot(setup, ["status", "--json"])?
  xsh_test.same_int(result.err, result.code, 0)?
  let report = json.decode(result.out)?
  xsh_test.same_int("pool", json.get(report, ["pool"], []).require(List[Any])?.len(), pool)?
  xsh_test.same_int("cpus", json.get(report, ["cpus"], []).require(List[Any])?.len(), pool)?
  let text = slot(setup, ["status"])?
  xsh_test.same_int(text.err, text.code, 0)?
  xsh_test.same("status", text.out.trim(), f"pool: {pool} CPUs, 0 held")?
  let reserved = slot(setup, ["status", "--json", "--reserve", "3"])?
  xsh_test.same_int("reserved cpus", json.get(json.decode(reserved.out)?, ["pool"], []).require(List[Any])?.len(), 1)
}

proc timeout_message_names_the_label_and_limit(setup: Setup) -> Result[Unit, Error] {
  let result = slot(setup, ["run", "--cpus", "1", "--timeout", "1", "--grace", "1", "--name", "slow", "--", "sleep", "300"])?
  xsh_test.same_int(result.err, result.code, 124)?
  xsh_test.has("stderr", result.err, "cpu-slot: slow timed out after 1s; ending its process group")?
  xsh_test.same_int("held", held(setup)?.len(), 0)
}

proc interactive_child_reads_the_terminal(setup: Setup) -> Result[Unit, Error] {
  let probe = xsh_test.exec(["sh", "-c", "command -v script"], source)?
  if probe.code != 0 { return Ok() }
  var words: List[Str] = []
  for word in slot_env(setup) + [tool.display()] + ["run", "--cpus", "1", "--", "sh", "-c", "read x; echo got:$x"] {
    words = words.push("'" + word.replace("'", with: "'\\''") + "'")
  }
  let inner = words.join(separator: " ")
  let ran = xsh_test.exec(["sh", "-c", "printf 'hello\\n' | script -qec '" + inner.replace("'", with: "'\\''") + "' /dev/null"], source, limit: 20s)?
  xsh_test.same_int("pty exit", ran.code, 0)?
  xsh_test.has("terminal line", ran.out, "got:hello")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let temp = fs.tempdir()?
  defer { temp.close()? }
  let dir = temp.host_path()?.resolve()?
  let setup = Setup(dir: dir, state: f"{dir}/state")
  match name {
    "command-runs-on-exactly-the-granted-cpus" => command_runs_on_exactly_the_granted_cpus(setup)
    "concurrent-jobs-get-disjoint-cpus-and-a-third-waits" => concurrent_jobs_get_disjoint_cpus_and_a_third_waits(setup)
    "timeout-ends-the-whole-process-group" => timeout_ends_the_whole_process_group(setup)
    "background-processes-end-when-the-command-exits" => background_processes_end_when_the_command_exits(setup)
    "sigterm-to-cpu-slot-ends-the-group" => sigterm_to_cpu_slot_ends_the_group(setup)
    "exit-status-passes-through" => exit_status_passes_through(setup)
    "request-larger-than-the-pool-is-a-usage-error" => request_larger_than_the_pool_is_a_usage_error(setup)
    "status-lists-holders-and-ignores-stale-metadata" => status_lists_holders_and_ignores_stale_metadata(setup)
    "usage-errors-exit-two-with-the-matching-usage" => usage_errors_exit_two_with_the_matching_usage(setup)
    "help-goes-to-stdout-and-exits-zero" => help_goes_to_stdout_and_exits_zero(setup)
    "missing-command-is-a-usage-error" => missing_command_is_a_usage_error(setup)
    "other-hosts-refuse-to-run" => other_hosts_refuse_to_run(setup)
    "unknown-command-exits-127-and-frees-the-cpus" => unknown_command_exits_127_and_frees_the_cpus(setup)
    "signal-death-exits-128-plus-the-signal" => signal_death_exits_128_plus_the_signal(setup)
    "child-does-not-inherit-the-lock-descriptors" => child_does_not_inherit_the_lock_descriptors(setup)
    "status-json-lists-the-whole-pool" => status_json_lists_the_whole_pool(setup)
    "timeout-message-names-the-label-and-limit" => timeout_message_names_the_label_and_limit(setup)
    "interactive-child-reads-the-terminal" => interactive_child_reads_the_terminal(setup)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const PORTABLE = ["usage-errors-exit-two-with-the-matching-usage", "help-goes-to-stdout-and-exits-zero", "missing-command-is-a-usage-error"]
const LINUX = [
  "command-runs-on-exactly-the-granted-cpus", "concurrent-jobs-get-disjoint-cpus-and-a-third-waits",
  "timeout-ends-the-whole-process-group", "background-processes-end-when-the-command-exits",
  "sigterm-to-cpu-slot-ends-the-group", "exit-status-passes-through", "request-larger-than-the-pool-is-a-usage-error",
  "status-lists-holders-and-ignores-stale-metadata", "unknown-command-exits-127-and-frees-the-cpus",
  "signal-death-exits-128-plus-the-signal", "child-does-not-inherit-the-lock-descriptors",
  "status-json-lists-the-whole-pool", "timeout-message-names-the-label-and-limit",
  "interactive-child-reads-the-terminal",
]
let kernel = xsh_test.exec(["uname", "-s"], source)?.out.trim()
let capable = supported()?
var chosen = if args.len() > 0 { args } else { PORTABLE + (if capable { LINUX } else if kernel != "Linux" { ["other-hosts-refuse-to-run"] } else { [] }) }
if !capable and args.len() == 0 { print "cpu-slot Linux cases skipped: they need Linux with 4 CPUs" }
var failures = 0
for name in chosen {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{chosen.len()} cases passed"
