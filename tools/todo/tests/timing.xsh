error TimingError = Invalid

type Timing = {wall: Int, cpu: Int}

proc measure(launcher: Str) -> Result[Timing, Error] {
  let command = process.command_argv(launcher, [launcher, "check"])
  let result = time.measure(command, quiet: true)?
  return Err(TimingError.Invalid(f"{launcher} check failed")) when !result.status.exited_with(0)
  Ok(Timing(wall: result.wall_ns, cpu: result.user_ns + result.system_ns))
}

proc median(values: List[Int]) -> Float {
  let ordered = values |> sort()
  (ordered[9] + ordered[10]).float() / 2000000.0
}

proc main() -> Result[Unit, Error] {
  let baseline = args[0]
  let candidate = args[1]
  for run_number in range(0, 3) {
    let _ = measure(baseline)?
    let _ = measure(candidate)?
  }
  var before: List[Timing] = []
  var after: List[Timing] = []
  for run_number in range(0, 20) {
    if run_number % 2 == 0 {
      before = before + [measure(baseline)?]
      after = after + [measure(candidate)?]
    } else {
      after = after + [measure(candidate)?]
      before = before + [measure(baseline)?]
    }
  }
  let python_wall = median([item.wall for item in before])
  let xsh_wall = median([item.wall for item in after])
  let python_cpu = median([item.cpu for item in before])
  let xsh_cpu = median([item.cpu for item in after])
  print f"todo check, 20 alternating pairs, median wall ms: Python {python_wall}, XSH {xsh_wall}"
  print f"median CPU ms: Python {python_cpu}, XSH {xsh_cpu}"
  Ok()
}

main()?
