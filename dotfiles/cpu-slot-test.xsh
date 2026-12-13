use xsh_test

type Setup = {dir: Path, state: Str}

let source = p".".resolve()?
let tool = fp"{source}/dotfiles/linux/.local/bin/cpu-slot"
let python = process.which("python3")?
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
  let script = "import os; print(sorted(os.sched_getaffinity(0))); print(os.environ['CPU_SLOT_CPUS'], os.environ['CPU_SLOT_COUNT'])"
  let result = slot(setup, ["run", "--cpus", "2", "--", python.display(), "-c", script])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.expect(result.out.trim().lines() == ["[0, 1]", "0,1 2"], f"unexpected output {json.encode(result.out)?}")
}

proc concurrent_jobs_get_disjoint_cpus_and_a_third_waits(setup: Setup) -> Result[Unit, Error] {
  let marker = fp"{setup.dir}/release"
  let script = "import os, sys, time\nprint(','.join(map(str, sorted(os.sched_getaffinity(0)))), flush=True)\nwhile not os.path.exists(" +
               json.encode(marker.display())? + "): time.sleep(0.05)\n"
  let first_out = fp"{setup.dir}/first.out"
  let second_out = fp"{setup.dir}/second.out"
  let first = start(setup, ["run", "--cpus", "2", "--name", "first", "--", python.display(), "-c", script], first_out)?
  defer { first.cancel("KILL") }
  let second = start(setup, ["run", "--cpus", "2", "--name", "second", "--", python.display(), "-c", script], second_out)?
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
  let third = start(setup, ["run", "--cpus", "1", "--", python.display(), "-c", "open(" + json.encode(started.display())? + ", 'w').close()"], fp"{setup.dir}/third.out")?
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
  let script = "import os, time\nprint('up', flush=True)\nwhile not os.path.exists(" + json.encode(release.display())? + "): time.sleep(0.05)"
  let output = fp"{setup.dir}/holder.out"
  let holder = start(setup, ["run", "--cpus", "1", "--name", "holder", "--", python.display(), "-c", script], output)?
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
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "command-runs-on-exactly-the-granted-cpus", "concurrent-jobs-get-disjoint-cpus-and-a-third-waits",
  "timeout-ends-the-whole-process-group", "background-processes-end-when-the-command-exits",
  "sigterm-to-cpu-slot-ends-the-group", "exit-status-passes-through", "request-larger-than-the-pool-is-a-usage-error",
  "status-lists-holders-and-ignores-stale-metadata",
]}
if !supported()? {
  print "cpu-slot tests skipped: they need Linux with 4 CPUs"
  exit 0
}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
