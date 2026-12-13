use xsh_test

type ProcRow = {pid: Int, ppid: Int, cpu: Str, start: Str, command: Str}

let source = p".".resolve()?
let tool = fp"{source}/dotfiles/base/.local/bin/cpu-guard"
let python = process.which("python3")?
let spin = "while True: pass"
let spawn_source = r"""
import os, subprocess, sys
for _ in range(2):
    child = subprocess.Popen([sys.executable, "-c", "while True: pass"], start_new_session=True)
    with open(sys.argv[1], "a") as pids:
        pids.write(f"{child.pid}\n")
while True: pass
"""
let adapter = r"""
import dataclasses
import importlib.machinery
import importlib.util
import json
import sys

loader = importlib.machinery.SourceFileLoader("cpu_guard", sys.argv[1])
spec = importlib.util.spec_from_loader("cpu_guard", loader)
assert spec is not None
guard = importlib.util.module_from_spec(spec)
sys.modules["cpu_guard"] = guard
loader.exec_module(guard)
mode, data = sys.argv[2], sys.argv[3]


def row(proc):
    return {**dataclasses.asdict(proc), "cpu": f"{proc.cpu:.3f}"}


if mode == "ps-time":
    print(f"{guard.parse_ps_time(data):.6f}")
elif mode == "ps":
    print(json.dumps(row(guard.parse_ps(data)[12])))
elif mode == "stat":
    print(json.dumps(row(guard.parse_proc_stat(99, data, 100))))
else:
    case = json.loads(data)
    detector = guard.Detector(cores=case["cores"], window=case["window"], spin=case["spin"])
    for now, cpu in case["steps"]:
        reason = detector.observe(now, {10: guard.Proc(10, 1, cpu, "s", "x")})
        print("-" if reason is None else reason)
"""

pure zeros(count: Int) -> List[Str] {
  ["0" for _ in range(count)]
}

proc library(mode: Str, data: Str) -> Result[Str, Error] {
  let result = xsh_test.exec([python.display(), "-I", "-B", "-c", adapter, tool.display(), mode, data], source)?
  xsh_test.same_int(f"{mode} exit", result.code, 0)?
  Ok(result.out)
}

proc run_guard(argv: List[Str], limit: Duration = 30s) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([python.display(), "-I", tool.display()] + argv, source, limit: limit)
}

proc stop_marked(marker: Str) -> Result[Unit, Error] {
  let _ = process.run(process.command_argv("pkill", ["pkill", "-f", marker], accept: [0, 1]))?
  Ok()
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
      xsh_test.same_int("missing command", run_guard(["--", f"{dir}/missing"])?.code, 127)?
      xsh_test.same_int("zero cores", run_guard(["--cores", "0", "--", "true"])?.code, 125)
    }
    "a-tree-over-its-core-limit-is-stopped-including-detached-grandchildren" => {
      let pids = fp"{dir}/pids"
      let started = time.now()
      let result = run_guard(["--cores", "1.5", "--window", "2", "--interval", "0.25", "--grace", "1", "--",
                          python.display(), "-c", spawn_source, pids.display()])?
      xsh_test.same_int(result.err, result.code, 124)?
      xsh_test.has("stderr", result.err, "cores over")?
      xsh_test.expect(time.now() - started < 15000, "guard took 15 seconds or longer")?
      let spawned = pids_in(pids)?
      xsh_test.same_int("spawned", spawned.len(), 2)?
      none_alive("detached", spawned)
    }
    "a-single-spinner-is-stopped-by-spin-even-under-the-core-limit" => {
      defer { stop_marked(dir.display())? }
      let result = run_guard(["--cores", "64", "--spin", "2", "--interval", "1", "--", python.display(), "-c", spin, dir.display()], limit: 120s)?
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
    "a-signal-to-the-guard-stops-the-tree" => {
      let pidfile = fp"{dir}/sleeper"
      let child = spawn process.command_argv(python.display(), [python.display(), "-I", tool.display(), "--interval", "0.25", "--grace", "1", "--",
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
  "help-names-the-maintainer-and-support-route", "status-passes-through",
  "a-tree-over-its-core-limit-is-stopped-including-detached-grandchildren",
  "a-single-spinner-is-stopped-by-spin-even-under-the-core-limit", "light-work-completes",
  "leftover-descendants-are-stopped-when-the-command-exits", "a-signal-to-the-guard-stops-the-tree",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
