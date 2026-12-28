##! Replay the installed disk hook against real filesystem counters in scratch homes.
use replay_common as rc

enum Arm { Incumbent, Interpreted, Compiled }
type Observation = {total: Int, output: Bytes, files: Map[Bytes]}
type DiskStatus = {path: Str, available_bytes: Int, total_bytes: Int, below_threshold: Bool, threshold_bytes: Int}
type Notice = {version: Int, notified_at: Float}

proc sample_low() -> Result[Bool, Error] {
  let volume = if system.uname()?.sysname == "Darwin" { p"/System/Volumes/Data" } else { p"/" }
  let sample = fs.statvfs(volume)?
  let unit = if sample.fragment_size != 0 { sample.fragment_size } else { sample.block_size }
  if unit <= 0 or sample.blocks <= 0 or sample.blocks_available < 0 or sample.blocks_available > sample.blocks {
    return Err(rc.invalid("invalid disk counters"))
  }
  Ok(sample.blocks_available * unit < 17179869184)
}

proc normalized(files: Map[Bytes], low: Bool) -> Result[Map[Bytes], Error] {
  var result: Map[Bytes] = {}
  for key in files.keys() {
    if key.ends_with("/notice.json") {
      let notice = json.decode(files[key].utf8()?)?.require(Notice)?
      if notice.version != 1 or notice.notified_at < 0.0 {
        return Err(rc.invalid("invalid notice state"))
      }
      result = result.set(key, b"valid notice")
    } else {
      result = result.set(key, files[key])
    }
  }
  if low and result.len() != 2 { return Err(rc.invalid("low disk did not create notice and lock")) }
  if !low and !result.is_empty() { return Err(rc.invalid("healthy disk created state")) }
  Ok(result)
}

proc observe(root: Path, executable: Path, arm: Arm, command: Str, low: Bool) -> Result[Observation, Error] {
  let world = rc.new_world(root, null, null)?
  if arm == Incumbent {
    let version = rc.execute_outcome([executable.display(), "--version"], b"", world.env, world.repo)?
    if version.exit_code != 0 or version.stderr != b"" or !(version.stdout.utf8()?.starts_with("usr-hook ")) {
      return Err(rc.invalid("incumbent did not identify itself as usr-hook"))
    }
  }
  let status_tool = if arm == Compiled { executable } else { world.home / ".local/bin/agent-disk-pressure" }
  let traced = rc.count_starts(world, "uname")?
  let status_env = if arm == Compiled { traced.env } else { world.env }
  let status = rc.execute_outcome([status_tool.display(), "status"], b"", status_env, world.repo)?
  rc.check_interrupted()?
  if rc.python_spawns(traced) != 0 { return Err(rc.invalid("status used the reference launcher")) }
  let parsed = json.decode(status.stdout.utf8()?)?.require(DiskStatus)?
  let volume = if system.uname()?.sysname == "Darwin" { "/System/Volumes/Data" } else { "/" }
  if status.exit_code != (if low { 1 } else { 0 }) or status.stderr != b"" or parsed.path != volume or
      parsed.threshold_bytes != 17179869184 or parsed.total_bytes <= 0 or parsed.available_bytes < 0 or
      parsed.available_bytes > parsed.total_bytes or parsed.below_threshold != low or
      (parsed.available_bytes < parsed.threshold_bytes) != low {
    return Err(rc.invalid("disk status disagrees with real counters"))
  }
  if !rc.world_files(world)?.is_empty() { return Err(rc.invalid("disk status changed state")) }
  let installed = world.home / ".local/bin/usr-hook"
  let witness = world.root / "starts"
  let entry = rc.root_path() / "tools/agent-disk-pressure/src/agent-disk-pressure.xsh"
  let module_dir = rc.root_path() / "tools/agent-disk-pressure/src"
  let run_tool = "exec " + shlex.quote(executable.display())
  let launch = match arm {
    Incumbent => run_tool + " disk"
    Compiled => run_tool + " hook"
    Interpreted => "XSH_MODULE_PATH=" + shlex.quote(module_dir.display()) + " " + run_tool + " " + shlex.quote(entry.display()) + " -- hook"
  }
  installed.write("#!/bin/sh\n[ \"$#\" -eq 1 ] && [ \"$1\" = disk ] || exit 2\nprintf x >> " + shlex.quote(witness.display()) + "\n" + launch + "\n", mode: 0o755)?
  let payload = b"{\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"Bash\"}"
  let first = rc.execute_outcome(rc.shell_argv(command), payload, traced.env, traced.repo)?
  rc.check_interrupted()?
  if (witness.read_text() ?? "") != "x" { return Err(rc.invalid("installed hook did not start exactly once")) }
  let expected_launcher_starts = 0
  if rc.python_spawns(traced) != expected_launcher_starts { return Err(rc.invalid("hook fell back to the reference launcher")) }
  if first.exit_code != 0 or first.stderr != b"" { return Err(rc.invalid("hook failed or wrote stderr")) }
  if low and first.stdout == b"" { return Err(rc.invalid("low disk produced no notice")) }
  if !low and first.stdout != b"" { return Err(rc.invalid("healthy disk produced a notice")) }
  let before_repeat = rc.world_files(world)?
  let files = normalized(before_repeat, low)?
  let second = rc.execute_outcome(rc.shell_argv(command), payload, traced.env, traced.repo)?
  rc.check_interrupted()?
  if (witness.read_text() ?? "") != "xx" { return Err(rc.invalid("installed hook did not start twice")) }
  if rc.python_spawns(traced) != 0 { return Err(rc.invalid("hook fell back to the reference launcher")) }
  if second.exit_code != 0 or second.stdout != b"" or second.stderr != b"" { return Err(rc.invalid("repeat hook was not silent")) }
  if rc.world_files(world)? != before_repeat { return Err(rc.invalid("repeat hook changed state")) }
  Ok(Observation(total: parsed.total_bytes, output: first.stdout, files: files))
}

## Compare the incumbent with the production XSH hook using actual disk counters.
export proc check(root: Path, incumbent: Path, command: Str, compiled: Path? = null) -> Result[Unit, Error] {
  let low = sample_low()?
  let native = observe(root / "incumbent", incumbent, Incumbent, command, low)?
  rc.check_interrupted()?
  let xsh = observe(root / "candidate", rc.xsh_exe()?, Interpreted, command, low)?
  if compiled != null {
    rc.check_interrupted()?
    let actual = observe(root / "compiled", compiled, Compiled, command, low)?
    if actual != native { return Err(rc.invalid("compiled disk candidate differs from incumbent")) }
  }
  if sample_low()? != low { return Err(rc.invalid("disk crossed the threshold during replay")) }
  if native != xsh { return Err(rc.invalid("candidate differs from incumbent")) }
  Ok()
}
