use xsh_test

type ProcRow = {pid: Int, ppid: Int, cpu: Str, start: Str, command: Str}

let source = p".".resolve()?
let tool = fp"{source}/dotfiles/base/.local/bin/cpu-guard"
let xsh = applet.current_exe()?
let spin = "while :; do :; done"
let spawn_source = r"""
let command = ["sh", "-c", "while :; do :; done", "sh", args[1]]
var started: List[Str] = []
for _ in range(2) {
  let child = spawn process.command_argv("sh", command, stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", detach: true)?
  started += [f"{child.pid}"]
}
fp"{args[0]}".write(started.join("\n") + "\n")?
while true {}
"""
let adapter = r"""
use cpu_guard

type Row = {pid: Int, ppid: Int, cpu: Str, start: Str, command: Str}
type Case = {cores: Any, window: Any, spin: Any, steps: List[List[Any]]}

pure number(value: Any) -> Result[Float, Error] {
  match value.require(Float) {
    Ok(whole) => Ok(whole)
    Err(_) => Ok(value.require(Int)?.float())
  }
}

pure shown(found: cpu_guard.Row) -> Result[Row, Error] {
  Ok(Row(pid: found.pid, ppid: found.ppid, cpu: found.cpu.format_number("f", 3)?, start: found.start, command: found.command))
}

let mode = args[0]
let data = args[1]
if mode == "ps-time" {
  print (cpu_guard.parse_ps_time(data)?.format_number("f", 6)?)
} else if mode == "ps" {
  print (json.encode(shown(cpu_guard.parse_ps(data)?["12"])?)?)
} else if mode == "stat" {
  print (json.encode(shown(cpu_guard.parse_proc_stat(99, data, 100)?)?)?)
} else {
  let case = json.decode(data)?.require(Case)?
  let limit: Float? = if case.spin == null { null } else { number(case.spin)? }
  var detector = cpu_guard.detector(number(case.cores)?, number(case.window)?, limit)
  for step in case.steps {
    let verdict = cpu_guard.observe(detector, number(step[0])?, [cpu_guard.Row(pid: 10, ppid: 1, cpu: number(step[1])?, start: "s", command: "x")])?
    detector = verdict.detector
    print (verdict.reason ?? "-")
  }
}
"""
let fixtures = fs.tempdir()?
let adapter_file = fp"{fixtures.host_path()?}/adapter.xsh"
let spawner_file = fp"{fixtures.host_path()?}/spawner.xsh"
adapter_file.write(adapter)?
spawner_file.write(spawn_source)?
let module_path = fp"{source}/tools/cpu-guard".display()

pure zeros(count: Int) -> List[Str] {
  ["0" for _ in range(count)]
}

proc library(mode: Str, data: Str) -> Result[Str, Error] {
  let result = xsh_test.exec([xsh.display(), adapter_file.display(), mode, data], source, overlay: xsh_test.single("XSH_MODULE_PATH", module_path))?
  xsh_test.same_int(f"{mode} exit", result.code, 0)?
  Ok(result.out)
}

proc run_guard(argv: List[Str], limit: Duration = 30s) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([tool.display()] + argv, source, limit: limit)
}

proc stop_marked(marker: Str) -> Result[Unit, Error] {
  let stopped = xsh_test.exec([fp"{source}/dotfiles/base/.local/bin/spkill".display(), "--many", marker], source)?
  xsh_test.expect(stopped.code == 0 or stopped.code == 1, f"spkill {marker}: exit {stopped.code}: {stopped.err}")
}

proc alive(pid: Int) -> Result[Bool, Error] {
  let stat = fp"/proc/{pid}/stat"
  if stat.exists()? {
    let parts = stat.read_text()?.split(")")
    return Ok(parts[parts.len() - 1].trim()[0..1] != "Z")
  }
  let listed = xsh_test.exec(["ps", "-o", "stat=", "-p", f"{pid}"], source)?
  Ok(listed.code == 0 and !listed.out.trim().starts_with("Z"))
}

proc none_alive(label: Str, pids: List[Int]) -> Result[Unit, Error] {
  for pid in pids {
    xsh_test.expect(!alive(pid)?, f"{label}: process {pid} survived")?
  }
  Ok()
}

# The guard on the ps route, which macOS always takes. On Linux it is a copy that is told there is no /proc.
# Null where ps cannot serve it.
proc ps_guard(dir: Path) -> Result[List[Str]?, Error] {
  if xsh_test.exec(["ps", "-A", "-o", "pid=,ppid=,time=,lstart=,command="], source)?.code != 0 { return Ok(null) }
  if !p"/proc/self/stat".exists()? { return Ok([tool.display()]) }
  let route = "  p\"/proc/self/stat\".exists()\n"
  let library_text = fp"{source}/tools/cpu-guard/cpu_guard.xsh".read_text()?
  xsh_test.has("the choice between /proc and ps", library_text, route)?
  fp"{dir}/cpu_guard.xsh".write(library_text.replace(route, with: "  Ok(false)\n"))?
  fp"{dir}/main.xsh".write(fp"{source}/tools/cpu-guard/main.xsh".read_text()?)?
  Ok([xsh.display(), f"{dir}/main.xsh", "--"])
}

# Starts the guard with a stderr that is full and that nobody reads. Only the ps route starts a program
# after a print, which is what makes XSH write it out.
proc unread_guard(dir: Path, argv: List[Str]) -> Result[ProcessHandle?, Error] {
  guard let command = ps_guard(dir)? else { return Ok(null) }
  let stuck = r"""mkfifo "$1"; exec 3<>"$1"; yes >&3 & sleep 1; kill $!; shift; exec "$@" 2>&3 3>&-"""
  let words = ["sh", "-c", stuck, "sh", f"{dir}/unread"] + command + argv
  Ok(spawn process.command_argv("sh", words, cwd: source, stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null")?)
}

type Family = {run: xsh_test.Run, grouped: Int, detached: Int}

# Guards a job with one child in its process group and one outside it. Once the guard has seen both, the job makes ps do what
# broken says, and then runs on or, when leaves is true, exits.
proc family(dir: Path, broken: Str, leaves: Bool) -> Result[Family?, Error] {
  guard let command = ps_guard(dir)? else { return Ok(null) }
  let bin = fp"{dir}/bin"
  bin.mkdir()?
  let real = process.which("ps")?
  xsh_test.write_exec(fp"{bin}/ps", f"#!/bin/sh\nif [ -e '{dir}/broken' ]; then\n{broken}\nfi\nexec '{real}' \"$@\"\n")?
  let detach = fp"{dir}/detach.xsh"
  detach.write(r"""
let child = spawn process.command_argv("sleep", ["sleep", "60"], stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", detach: true)?
fp"{args[0]}".write(f"{child.pid}\n")?
time.sleep(1s)?
""")?
  let job = r"""sleep 60 & echo $! > "$1/grouped"; "$2" "$1/detach.xsh" "$1/detached"; : > "$1/broken"; """ + (if leaves { "exit 7" } else { "sleep 60" })
  let ran = xsh_test.exec(command + ["--interval", "0.25", "--grace", "3", "--", "sh", "-c", job, "sh", dir.display(), xsh.display()], source,
                          overlay: xsh_test.single("PATH", f"{bin}:{env.get("PATH")?}"), limit: 20s)?
  Ok(Family(run: ran, grouped: pids_in(fp"{dir}/grouped")?[0], detached: pids_in(fp"{dir}/detached")?[0]))
}

proc ended(label: Str, pidfile: Path) -> Result[Unit, Error] {
  for _ in range(300) {
    if pidfile.exists()? and !pidfile.read_text()?.trim().is_empty() {
      var living = 0
      for pid in pids_in(pidfile)? { if alive(pid)? { living += 1 } }
      return Ok() when living == 0
    }
    time.sleep(50ms)?
  }
  Err(xsh_test.TestError.Failed(f"{label}: the tree outlived the guard's limit by far, or never started"))
}

proc pids_in(location: Path) -> Result[List[Int], Error] {
  Ok([line.trim().parse_int() ?? 0 for line in location.read_text()?.lines() if !line.trim().is_empty()])
}

proc ps_time(text: Str, want: Str) -> Result[Unit, Error] {
  xsh_test.same(text, library("ps-time", text)?.trim(), want)
}

proc steps(cores: Str, window: Str, limit: Str, moves: Str) -> Result[List[Str], Error] {
  Ok(library("detector", f"""{{"cores": {cores}, "window": {window}, "spin": {limit}, "steps": {moves}}}""")?.lines())
}

proc quiet(label: Str, lines: List[Str], count: Int) -> Result[Unit, Error] {
  for line in lines[0..count] {
    xsh_test.same(label, line, "-")?
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let dir = scratch.host_path()?
  match name {
    "ps-time-formats" => {
      ps_time("0:01.23", "1.230000")?
      ps_time("84:29.40", "5069.400000")?
      ps_time("1:02:03", "3723.000000")?
      ps_time("2-03:04:05", f"{2 * 86400 + 3 * 3600 + 4 * 60 + 5}.000000")
    }
    "ps-rows-keep-spaced-start-and-command" => {
      let row = json.decode(library("ps", "  12     1   1:02.50 Sun Nov 15 09:12:37 2026     cargo test --quiet\n")?)?.require(ProcRow)?
      xsh_test.expect(row == ProcRow(pid: 12, ppid: 1, cpu: "62.500", start: "Sun Nov 15 09:12:37 2026", command: "cargo test --quiet"), f"row: {json.encode(row)?}")
    }
    "proc-stat-with-parentheses-in-the-command-name" => {
      let fields = ["R", "7"] + zeros(9) + ["250", "50"] + zeros(6) + ["4242"] + zeros(20)
      let row = json.decode(library("stat", "99 (a) (b) " + fields.join(" "))?)?.require(ProcRow)?
      xsh_test.expect(row == ProcRow(pid: 99, ppid: 7, cpu: "3.000", start: "4242", command: "a) (b"), f"row: {json.encode(row)?}")
    }
    "tree-average-trips-only-after-a-full-window-above-the-limit" => {
      let seen = steps("2", "4", "null", "[[0, 0], [2, 6], [4, 12]]")?
      quiet("early", seen, 2)?
      xsh_test.has("trip", seen[2], "cores over")
    }
    "load-at-the-limit-passes" => {
      let moves = "[" + [f"[{index * 2}, {index * 6}.0]" for index in range(10)].join(", ") + "]"
      let seen = steps("3", "4", "null", moves)?
      xsh_test.same_int("steps", seen.len(), 10)?
      quiet("limit", seen, 10)
    }
    "spin-needs-one-process-at-a-full-core-for-the-whole-period" => {
      let seen = steps("64", "4", "3", "[[0, 0], [2, 2], [3, 2.2], [5, 4.2], [7, 6.2]]")?
      quiet("early", seen, 4)?
      xsh_test.has("trip", seen[4], "held a full core")
    }
    "help-examples-and-bare-invocation" => {
      let results = [run_guard(["-h"])?, run_guard(["--help"])?, run_guard([])?]
      for result in results {
        xsh_test.same_int(result.err, result.code, 0)?
        xsh_test.same("help output", result.out, results[0].out)?
      }
      let help = results[0].out
      let examples = [line.trim()[10..line.trim().byte_len()] for line in help.lines() if line.starts_with("  cpu-guard ")]
      xsh_test.has("examples heading", help, "Examples:\n")?
      xsh_test.expect(examples.len() > 0, "no examples in help")?
      let options = help.split("Examples:")[0]
      for example in examples {
        for word in example.fields() {
          if word.starts_with("--") and word != "--" {
            xsh_test.has("example option", options, word)?
          }
        }
      }
      Ok()
    }
    "help-names-the-maintainer-and-support-route" => {
      let result = run_guard(["--help"])?
      xsh_test.same_int("exit", result.code, 0)?
      xsh_test.has("maintainer", result.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr")?
      xsh_test.has("route", result.out, "dotfiles/base/.agents/instructions/owned-tools.md")
    }
    "status-passes-through" => {
      xsh_test.same_int("exit 3", run_guard(["--", "sh", "-c", "exit 3"])?.code, 3)?
      xsh_test.same_int("killed by KILL", run_guard(["--", "sh", "-c", "kill -9 $$"])?.code, 137)?
      xsh_test.same_int("missing command", run_guard(["--", f"{dir}/missing"])?.code, 127)?
      xsh_test.same_int("zero cores", run_guard(["--cores", "0", "--", "true"])?.code, 125)
    }
    "option-parsing-follows-the-argparse-contract" => {
      let usage = "usage: cpu-guard [--cores N] [--window S] [--spin S] [--grace S] [--interval S] -- COMMAND [ARG...]\n"
      for argv in [["--co=2", "--", "true"], ["--cores=2", "--window", "1", "true"], ["--cores", "1", "--cores", "2", "--", "true"],
                   ["--", "true", "--cores", "2"], ["--cores", "2", "true", "--window", "x"]] {
        let result = run_guard(argv)?
        xsh_test.same_int(argv.join(" "), result.code, 0)?
      }
      let bare = run_guard(["--"])?
      xsh_test.same_int("bare separator exit", bare.code, 125)?
      xsh_test.same("bare separator stderr", bare.err, usage)?
      let separated = run_guard(["--", "--cores", "2"])?
      xsh_test.same_int("option after separator is the command", separated.code, 127)?
      xsh_test.same("option after separator stderr", separated.err, "cpu-guard: [Errno 2] No such file or directory: '--cores'\n")?
      let unknown = run_guard(["--bogus"])?
      xsh_test.same_int("unknown exit", unknown.code, 2)?
      xsh_test.same("unknown stderr", unknown.err, usage + "cpu-guard: error: unrecognized arguments: --bogus\n")?
      let invalid = run_guard(["--cores", "abc", "--", "true"])?
      xsh_test.same_int("invalid exit", invalid.code, 2)?
      xsh_test.same("invalid stderr", invalid.err, usage + "cpu-guard: error: argument --cores: invalid float value: 'abc'\n")?
      let missing = run_guard(["--spin"])?
      xsh_test.same_int("missing exit", missing.code, 2)?
      xsh_test.same("missing stderr", missing.err, usage + "cpu-guard: error: argument --spin: expected one argument\n")?
      let negative = run_guard(["--cores", "-1", "--", "true"])?
      xsh_test.same_int("negative exit", negative.code, 125)?
      xsh_test.same("negative stderr", negative.err, usage)
    }
    "a-tree-over-its-core-limit-is-stopped-including-detached-grandchildren" => {
      let pids = fp"{dir}/pids"
      let started = time.now()
      defer { stop_marked(dir.display())? }
      let result = run_guard(["--cores", "1.5", "--window", "2", "--interval", "0.25", "--grace", "1", "--",
                          xsh.display(), spawner_file.display(), pids.display(), dir.display()])?
      xsh_test.same_int(result.err, result.code, 124)?
      xsh_test.has("stderr", result.err, "cores over")?
      xsh_test.expect(time.now() - started < 15000, "guard took 15 seconds or longer")?
      let spawned = pids_in(pids)?
      xsh_test.same_int("spawned", spawned.len(), 2)?
      none_alive("detached", spawned)
    }
    "a-single-spinner-is-stopped-by-spin-even-under-the-core-limit" => {
      defer { stop_marked(dir.display())? }
      let result = run_guard(["--cores", "64", "--spin", "2", "--interval", "1", "--", "sh", "-c", spin, "sh", dir.display()], limit: 120s)?
      xsh_test.same_int(result.err, result.code, 124)?
      xsh_test.has("stderr", result.err, "held a full core")
    }
    "light-work-completes" => {
      let result = run_guard(["--cores", "1", "--window", "1", "--spin", "5", "--interval", "0.25", "--", "sh", "-c", "sleep 2; echo done"])?
      xsh_test.same_int(result.err, result.code, 0)?
      xsh_test.same("stdout", result.out, "done\n")
    }
    "leftover-descendants-are-stopped-when-the-command-exits" => {
      let pidfile = fp"{dir}/sleeper"
      let result = run_guard(["--interval", "0.25", "--grace", "1", "--", "sh", "-c", r"""sleep 300 & echo $! > "$1"; sleep 1""", "sh", pidfile.display()])?
      xsh_test.same_int(result.err, result.code, 0)?
      xsh_test.has("stderr", result.err, "leftover")?
      none_alive("leftover", pids_in(pidfile)?)
    }
    "a-tree-is-stopped-when-nobody-reads-stderr" => {
      defer { stop_marked(dir.display())? }
      let pidfile = fp"{dir}/spinner"
      let started = unread_guard(dir, ["--cores", "0.5", "--window", "2", "--interval", "0.25", "--grace", "1", "--",
                                       "sh", "-c", r"""echo $$ > "$1"; """ + spin, "sh", pidfile.display()])?
      guard let child = started else { return Ok() }
      defer { child.cancel("KILL")? }
      ended("over the limit", pidfile)
    }
    "leftovers-are-stopped-when-nobody-reads-stderr" => {
      let pidfile = fp"{dir}/sleeper"
      let started = unread_guard(dir, ["--interval", "0.25", "--grace", "1", "--",
                                       "sh", "-c", r"""sleep 60 & echo $! > "$1"; sleep 1""", "sh", pidfile.display()])?
      guard let child = started else { return Ok() }
      defer { child.cancel("KILL")? }
      ended("leftover", pidfile)
    }
    "the-tree-is-stopped-when-the-processes-cannot-be-listed" => {
      let started = family(dir, r"""case "$1" in -A) exit 1 ;; esac""", false)?
      guard let seen = started else { return Ok() }
      defer { let _ = process.kill(seen.detached, "KILL") }
      xsh_test.same_int(seen.run.err, seen.run.code, 125)?
      xsh_test.has("stderr", seen.run.err, "sampling failed: ps failed")?
      none_alive("listing failed", [seen.grouped, seen.detached])
    }
    "leftovers-are-stopped-when-the-processes-cannot-be-listed" => {
      let started = family(dir, r"""case "$1" in -A) exit 1 ;; esac""", true)?
      guard let seen = started else { return Ok() }
      defer { let _ = process.kill(seen.detached, "KILL") }
      xsh_test.same_int(seen.run.err, seen.run.code, 7)?
      none_alive("listing failed at the end", [seen.grouped, seen.detached])
    }
    "an-empty-process-list-stops-the-group-and-names-the-rest" => {
      let started = family(dir, "exit 0", false)?
      guard let seen = started else { return Ok() }
      defer { let _ = process.kill(seen.detached, "KILL") }
      xsh_test.same_int(seen.run.err, seen.run.code, 125)?
      none_alive("empty list", [seen.grouped])?
      xsh_test.has("stderr", seen.run.err, f"may still run: {seen.detached}\n")
    }
    "a-process-with-a-reused-number-is-left-alone" => {
      let started = family(dir, r"""case "$1" in -A) exit 1 ;; esac; """ + f"'{process.which("ps")?}' " + r""""$@" | sed 's/[0-9]*$/1999/'; exit 0""", false)?
      guard let seen = started else { return Ok() }
      defer { let _ = process.kill(seen.detached, "KILL") }
      xsh_test.same_int(seen.run.err, seen.run.code, 125)?
      none_alive("reused number", [seen.grouped])?
      xsh_test.expect(alive(seen.detached)?, "a process with another start time was killed")
    }
    "a-signal-to-the-guard-stops-the-tree" => {
      let pidfile = fp"{dir}/sleeper"
      let child = spawn process.command_argv(tool.display(), [tool.display(), "--interval", "0.25", "--grace", "1", "--",
                                              "sh", "-c", r"""sleep 300 & echo $! > "$1"; wait""", "sh", pidfile.display()],
                                             stdin: p"/dev/null", stdout: p"/dev/null", stderr: fp"{dir}/stderr")?
      defer { child.cancel("KILL")? }
      var ready = false
      for _ in range(100) {
        if pidfile.exists()? and !pidfile.read_text()?.trim().is_empty() {
          ready = true
          break
        }
        time.sleep(100ms)?
      }
      xsh_test.expect(ready, "sleeper pid was never written")?
      time.sleep(500ms)?
      xsh_test.send_signal(child.pid, "TERM")?
      let status = xsh_test.reaped([child], 15s)?
      xsh_test.same_int("guard exit", status.exit_code()?, 143)?
      none_alive("signal", pids_in(pidfile)?)
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "ps-time-formats", "ps-rows-keep-spaced-start-and-command", "proc-stat-with-parentheses-in-the-command-name",
  "tree-average-trips-only-after-a-full-window-above-the-limit", "load-at-the-limit-passes",
  "spin-needs-one-process-at-a-full-core-for-the-whole-period", "help-examples-and-bare-invocation",
  "help-names-the-maintainer-and-support-route", "status-passes-through", "option-parsing-follows-the-argparse-contract",
  "a-tree-over-its-core-limit-is-stopped-including-detached-grandchildren",
  "a-single-spinner-is-stopped-by-spin-even-under-the-core-limit", "light-work-completes",
  "leftover-descendants-are-stopped-when-the-command-exits", "a-tree-is-stopped-when-nobody-reads-stderr",
  "leftovers-are-stopped-when-nobody-reads-stderr", "the-tree-is-stopped-when-the-processes-cannot-be-listed",
  "leftovers-are-stopped-when-the-processes-cannot-be-listed", "an-empty-process-list-stops-the-group-and-names-the-rest",
  "a-process-with-a-reused-number-is-left-alone", "a-signal-to-the-guard-stops-the-tree",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
fixtures.close()?
exit 1 when failures > 0
print f"{cases.len()} cases passed"
