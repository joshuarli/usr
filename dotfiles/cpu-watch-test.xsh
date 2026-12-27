use xsh_test

let source = p".".resolve()?
let tool = fp"{source}/dotfiles/base/.local/bin/cpu-watch"
let xsh = applet.current_exe()?
let module_path = fp"{source}/tools/cpu-guard".display()

let adapter = r"""
use cpu_guard

export type Case = {cores: Any, steps: List[List[Any]], age_floor: Any, allow: List[Str], own_pid: Int, boot: Any, ticks: Any}
export type OutRow = {pid: Int, tier: Str, rate: Str, streak: Str, age: Str}

pure number(value: Any) -> Result[Float, Error] {
  match value.require(Float) {
    Ok(whole) => Ok(whole)
    Err(_) => Ok(value.require(Int)?.float())
  }
}

pure shown(row: cpu_guard.HostFinding) -> Result[OutRow, Error] {
  Ok(OutRow(pid: row.pid, tier: row.tier, rate: row.rate.format_number("f", 2)?, streak: row.streak.format_number("f", 1)?,
           age: if row.age != null { row.age.format_number("f", 1)? } else { "-" }))
}

let mode = args[0]
let data = args[1]
if mode == "thresholds" {
  let t = cpu_guard.host_thresholds(number(json.decode(data)?)?)
  print json.encode({observe: t.observe_cores, warn: t.warn_cores, act: t.act_cores})?
} else {
  let case = json.decode(data)?.require(Case)?
  var snapshot = cpu_guard.HostSnapshot(at: 0.0, previous: {}, first_seen: {}, streaks: {}, rates: {}, reported: {})
  let thresholds = cpu_guard.host_thresholds(number(case.cores)?)
  let boot: Float? = if case.boot == null { null } else { number(case.boot)? }
  let ticks = if case.ticks == null { 100 } else { number(case.ticks)?.round() ?? 100 }
  for raw_step in case.steps {
    let step = raw_step.require(List[Any])?
    let at = number(step[0])?
    var rows: List[cpu_guard.Row] = []
    for raw_row in step[1..] {
      let row = raw_row.require(List[Any])?
      rows += [cpu_guard.Row(pid: number(row[0])?.round() ?? 0, ppid: number(row[1])?.round() ?? 0,
                            cpu: number(row[2])?, start: f"{number(row[3])?.round() ?? 0}", command: row[4].require(Str)?)]
    }
    let report = cpu_guard.host_observe(snapshot, at, rows, thresholds, ticks, boot, number(case.age_floor)?, case.own_pid, case.allow)?
    snapshot = report.snapshot
    print json.encode([shown(finding)? for finding in report.findings])?
  }
}
"""

let fixtures = fs.tempdir()?
let adapter_file = fp"{fixtures.host_path()?}/adapter.xsh"
adapter_file.write(adapter)?

proc library(mode: Str, data: Str) -> Result[Str, Error] {
  let result = xsh_test.exec([xsh.display(), adapter_file.display(), mode, data], source, overlay: xsh_test.single("XSH_MODULE_PATH", module_path))?
  xsh_test.same_int(f"{mode} exit", result.code, 0)?
  Ok(result.out)
}

proc run_watch(argv: List[Str], limit: Duration = 30s) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([tool.display()] + argv, source, limit: limit)
}

proc thresholds(cores: Str) -> Result[Str, Error] {
  Ok(library("thresholds", cores)?.trim())
}

proc steps(case: Str) -> Result[List[Str], Error] {
  Ok(library("observe", case)?.lines())
}

proc row_json(step: List[Str]) -> Str {
  "[" + step.join(", ") + "]"
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let dir = scratch.host_path()?
  match name {
    "thresholds-scale-with-host-cores" => {
      let small = json.decode(thresholds("8")?)?
      xsh_test.same_int("small warn", json.get(small, ["warn"], -1).require(Float)?.round() ?? -1, 4)?
      xsh_test.same_int("small act", json.get(small, ["act"], -1).require(Float)?.round() ?? -1, 2)?
      let large = json.decode(thresholds("64")?)?
      xsh_test.same_int("large warn", json.get(large, ["warn"], -1).require(Float)?.round() ?? -1, 8)?
      xsh_test.same_int("large act", json.get(large, ["act"], -1).require(Float)?.round() ?? -1, 4)?
      Ok()
    }
    "first-sample-only-baselines" => {
      let seen = steps(r"""{"cores": 32, "age_floor": 900, "allow": [], "own_pid": 9999, "boot": null, "ticks": 100, "steps": [[0, [42, 1, 100.0, 100, "spinner"]]]}""")?
      xsh_test.same_int("steps", seen.len(), 1)?
      xsh_test.same("no findings", seen[0], "[]")
    }
    "observe-fires-after-a-sustained-streak" => {
      let case = r"""{"cores": 32, "age_floor": 900, "allow": [], "own_pid": 9999, "boot": null, "ticks": 100, "steps": [
        [0, [42, 1, 0.0, 100, "spinner"]], [60, [42, 1, 120.0, 100, "spinner"]], [120, [42, 1, 240.0, 100, "spinner"]], [180, [42, 1, 360.0, 100, "spinner"]]]}"""
      let seen = steps(case)?
      xsh_test.same("early", seen[0], "[]")?
      xsh_test.same("second", seen[1], "[]")?
      xsh_test.same("third", seen[2], "[]")?
      let findings = json.decode(seen[3])?.require(List[Any])?
      xsh_test.same_int("findings", findings.len(), 1)?
      xsh_test.same("tier", json.get(findings[0], ["tier"], "").require(Str)?, "observe")?
      xsh_test.same_int("pid", json.get(findings[0], ["pid"], -1).require(Int)?, 42)
    }
    "streak-resets-below-half-threshold" => {
      let case = r"""{"cores": 32, "age_floor": 900, "allow": [], "own_pid": 9999, "boot": null, "ticks": 100, "steps": [
        [0, [42, 1, 0.0, 100, "spinner"]], [60, [42, 1, 120.0, 100, "spinner"]], [120, [42, 1, 121.0, 100, "spinner"]], [180, [42, 1, 181.0, 100, "spinner"]]]}"""
      let seen = steps(case)?
      for line in seen { xsh_test.same("quiet", line, "[]")? }
      Ok()
    }
    "allowlisted-and-own-processes-are-exempt" => {
      let case = r"""{"cores": 32, "age_floor": 900, "allow": ["qemu-system", "chrome"], "own_pid": 9999, "boot": null, "ticks": 100, "steps": [
        [0, [42, 1, 0.0, 100, "qemu-system-x86_64 -m 8192"], [43, 1, 0.0, 101, "chrome --headless"], [9999, 1, 0.0, 102, "cpu-watch once"]],
        [300, [42, 1, 600.0, 100, "qemu-system-x86_64 -m 8192"], [43, 1, 600.0, 101, "chrome --headless"], [9999, 1, 600.0, 102, "cpu-watch once"]]]}"""
      let seen = steps(case)?
      for line in seen { xsh_test.same("exempt", line, "[]")? }
      Ok()
    }
    "act-requires-an-old-orphan" => {
      let case = r"""{"cores": 32, "age_floor": 900, "allow": [], "own_pid": 9999, "boot": 0, "ticks": 100, "steps": [
        [0, [42, 1, 0.0, 0, "spinner"], [43, 55, 0.0, 0, "spinner"], [44, 55, 0.0, 0, "spinner"]],
        [700, [42, 1, 1400.0, 0, "spinner"], [43, 55, 5600.0, 0, "spinner"], [44, 55, 5600.0, 0, "spinner"]],
        [1400, [42, 1, 2800.0, 0, "spinner"], [43, 55, 11200.0, 0, "spinner"], [44, 55, 11200.0, 0, "spinner"]],
        [2100, [42, 1, 4200.0, 0, "spinner"], [43, 55, 16800.0, 0, "spinner"], [44, 55, 16800.0, 0, "spinner"]],
        [2800, [42, 1, 5600.0, 0, "spinner"], [43, 55, 22400.0, 0, "spinner"], [44, 55, 22400.0, 0, "spinner"]]]}"""
      let seen = steps(case)?
      xsh_test.same("first", seen[0], "[]")?
      xsh_test.same("second", seen[1], "[]")?
      xsh_test.same("third", seen[2], "[]")?
      let fourth = json.decode(seen[3])?.require(List[Any])?
      xsh_test.same_int("fourth findings", fourth.len(), 3)?
      let acts_fourth = [found for found in fourth if json.get(found, ["tier"], "").require(Str)? == "act"]
      xsh_test.same_int("fourth act count", acts_fourth.len(), 1)?
      xsh_test.same_int("fourth act pid", json.get(acts_fourth[0], ["pid"], -1).require(Int)?, 42)?
      let findings = json.decode(seen[4])?.require(List[Any])?
      xsh_test.same_int("findings", findings.len(), 3)?
      let tiers = [json.get(found, ["tier"], "").require(Str)? for found in findings]
      xsh_test.expect("act" in tiers and "warn" in tiers, f"tiers: {tiers.join(", ")}")?
      let acts = [found for found in findings if json.get(found, ["tier"], "").require(Str)? == "act"]
      xsh_test.same_int("act count", acts.len(), 1)?
      xsh_test.same_int("act pid", json.get(acts[0], ["pid"], -1).require(Int)?, 42)
    }
    "help-examples-and-bare-invocation" => {
      let results = [run_watch(["-h"])?, run_watch(["--help"])?, run_watch([])?]
      for result in results {
        xsh_test.same_int(result.err, result.code, 0)?
        xsh_test.same("help output", result.out, results[0].out)?
      }
      let help = results[0].out
      let examples = [line.trim()[10..line.trim().byte_len()] for line in help.lines() if line.starts_with("  cpu-watch ")]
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
      let result = run_watch(["--help"])?
      xsh_test.same_int("exit", result.code, 0)?
      xsh_test.has("maintainer", result.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr")?
      xsh_test.has("route", result.out, "dotfiles/base/.agents/instructions/owned-tools.md")
    }
    "once-writes-a-snapshot-status-reads-it" => {
      let state = fp"{dir}/state"
      xsh_test.same_int("first once", run_watch(["once", "--state-dir", state.display(), "--interval", "60"])?.code, 0)?
      xsh_test.expect(fp"{state}/snapshot.json".exists()?, "snapshot was not written")?
      let status = run_watch(["status", "--state-dir", state.display()])?
      xsh_test.same_int("status exit", status.code, 0)?
      xsh_test.has("status", status.out, "last sample")?
      xsh_test.same_int("second once", run_watch(["once", "--state-dir", state.display(), "--interval", "60"])?.code, 0)
    }
    "missing-state-and-bad-options" => {
      let state = fp"{dir}/empty-state"
      let status = run_watch(["status", "--state-dir", state.display()])?
      xsh_test.same_int("empty status exit", status.code, 0)?
      xsh_test.same("empty status", status.out.trim(), "cpu-watch: no snapshot yet")?
      xsh_test.same_int("unknown exit", run_watch(["bogus"])?.code, 2)?
      xsh_test.same_int("negative cores", run_watch(["once", "--cores", "-1"])?.code, 2)?
      xsh_test.same_int("bad interval", run_watch(["once", "--interval", "x"])?.code, 2)?
      xsh_test.same_int("kill with value", run_watch(["once", "--kill=1"])?.code, 2)
    }
    # systemd counts OnUnitActiveSec from the service's last run, so alone it never starts a service that has not run since boot.
    "the-timer-starts-the-first-run" => {
      let timer = fp"{source}/dotfiles/linux/.config/systemd/user/cpu-watch.timer".read_text()?
      xsh_test.has("again after each run", timer, "\nOnUnitActiveSec=60s\n")?
      xsh_test.has("from the timer's own start", timer, "\nOnActiveSec=60s\n")
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "thresholds-scale-with-host-cores", "first-sample-only-baselines", "observe-fires-after-a-sustained-streak",
  "streak-resets-below-half-threshold", "allowlisted-and-own-processes-are-exempt", "act-requires-an-old-orphan",
  "help-examples-and-bare-invocation", "help-names-the-maintainer-and-support-route",
  "once-writes-a-snapshot-status-reads-it", "missing-state-and-bad-options", "the-timer-starts-the-first-run",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
fixtures.close()?
exit 1 when failures > 0
print f"{cases.len()} cases passed"
