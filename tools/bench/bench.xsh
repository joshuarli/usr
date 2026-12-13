##! bench: time representative sync, mdtool and todo journeys on scratch fixtures and validate every run.

use oracle
use workload

const USAGE = "usage: bench.sh [-h] [--rounds ROUNDS] [--only ONLY] [--json] [--keep] [--work WORK] [--list] [--experiment]\n                 [--xsh XSH] [--xsh-buildlib XSH_BUILDLIB] [--xsh-prepared {off,miss,hit}]\n"

const HELP = USAGE + "\nTime representative sync, mdtool and todo journeys on scratch fixtures under --work (default .work/bench); every run's output is validated.\n\noptions:\n  -h, --help            show this help message and exit\n  --rounds ROUNDS       interleaved rounds per workload (default: 5)\n  --only ONLY           comma-separated workload names to run\n  --json                print one JSON object instead of a table\n  --keep                keep the scratch fixture directory\n  --work WORK           directory that holds the scratch fixture (default: .work/bench)\n  --list                list workload names and journeys\n  --experiment          emit one evaluation sample for the experiment runner\n  --xsh XSH             absolute xsh binary to run the sync rows with instead of the runtime pinned in bootstrap/xsh-runtime.lock\n  --xsh-buildlib XSH_BUILDLIB\n                        absolute buildlib xsh module directory for --xsh\n  --xsh-prepared {off,miss,hit}\n                        XSH prepared-program cache state for the xsh rows: off (prepare from source, store nothing), miss (an empty cache each run, default) or hit (one shared cache, warmed before the rounds)\n"

type Options = {rounds: Int, only: List[Str], as_json: Bool, keep: Bool, work: Str?, list: Bool, experiment: Bool,
                binary: Str?, buildlib: Str?, cache: workload.Cache}

enum Parsed { Show(Str), Usage(Str), Run(Options) }

type Samples = {wall: List[Int], cpu: List[Int], maxrss: List[Int]}

type Summary = {name: Str, journey: Str, rounds: Int, wall_median: Int, wall_min: Int, wall_max: Int, cpu_median: Int, maxrss: Int}

proc cache_name(cache: workload.Cache) -> Str {
  match cache {
    workload.Off => "off"
    workload.Miss => "miss"
    workload.Hit => "hit"
  }
}

proc cache_of(text: Str) -> workload.Cache? {
  match text {
    "off" => workload.Off
    "miss" => workload.Miss
    "hit" => workload.Hit
    else => null
  }
}

proc parse(words: List[Str]) -> Parsed {
  var rounds = 5
  var only: List[Str] = []
  var as_json = false
  var keep = false
  var work: Str? = null
  var list = false
  var experiment = false
  var binary: Str? = null
  var buildlib: Str? = null
  var cache = workload.Miss
  var extras: List[Str] = []
  var index = 0
  while index < words.len() {
    let word = words[index]
    index += 1
    let equals = word.find("=")
    let cut = equals ?? 0
    let name = if word.starts_with("--") and equals != null { word[0..cut] } else { word }
    let inline: Str? = if word.starts_with("--") and equals != null { word[cut + 1..] } else { null }
    if name == "-h" or name == "--help" { return Show(HELP) }
    if name == "--json" { as_json = true; continue }
    if name == "--keep" { keep = true; continue }
    if name == "--list" { list = true; continue }
    if name == "--experiment" { experiment = true; continue }
    if name in ["--rounds", "--only", "--work", "--xsh", "--xsh-buildlib", "--xsh-prepared"] {
      var value: Str = ""
      if let given = inline {
        value = given
      } else if index < words.len() {
        value = words[index]
        index += 1
      } else {
        return Usage(f"argument {name}: expected one argument")
      }
      if name == "--rounds" {
        match value.parse_int() {
          Ok(count) => { rounds = count }
          Err(_) => { return Usage(f"argument --rounds: invalid int value: '{value}'") }
        }
      } else if name == "--only" {
        only = value.split(",")
      } else if name == "--work" {
        work = value
      } else if name == "--xsh" {
        binary = value
      } else if name == "--xsh-buildlib" {
        buildlib = value
      } else {
        if let chosen = cache_of(value) {
          cache = chosen
        } else {
          return Usage(f"argument --xsh-prepared: invalid choice: '{value}' (choose from 'off', 'miss', 'hit')")
        }
      }
      continue
    }
    extras = extras.push(word)
  }
  return Usage("unrecognized arguments: " + extras.join(separator: " ")) when !extras.is_empty()
  let has_binary = binary != null
  let has_buildlib = buildlib != null
  return Usage("--xsh and --xsh-buildlib go together") when has_binary != has_buildlib
  if let given = binary {
    let directory = buildlib ?? ""
    let usable = given.starts_with("/") and directory.starts_with("/") and runnable(given) and installable(directory)
    return Usage("--xsh must be an absolute executable and --xsh-buildlib an absolute directory holding install.xsh") when !usable
  }
  return Usage("--rounds must be at least 1") when rounds < 1
  Run(Options(rounds: if experiment { 1 } else { rounds }, only: [name for name in only if name != ""], as_json: as_json, keep: keep, work: work,
              list: list, experiment: experiment, binary: binary, buildlib: buildlib, cache: cache))
}

proc installable(directory: Str) -> Bool {
  match fp"{directory}/install.xsh".is_file() {
    Ok(found) => found
    Err(_) => false
  }
}

proc runnable(location: Str) -> Bool {
  match fs.stat(Path(location)) {
    Ok(stat) => stat.kind == "file" and stat.mode.bit_and(73) != 0
    Err(_) => false
  }
}

proc pad_right(text: Str, width: Int) -> Str {
  let missing = width - text.count_chars()
  if missing > 0 { text + [" " for step in range(0, missing)].join(separator: "") } else { text }
}

proc pad_left(text: Str, width: Int) -> Str {
  let missing = width - text.count_chars()
  if missing > 0 { [" " for step in range(0, missing)].join(separator: "") + text } else { text }
}

proc tenths(value: Int) -> Str { f"{value / 10}.{value % 10}" }

proc as_float(value: Int) -> Result[Float, Error] { tenths(value).parse_float() }

proc milli(value: Int) -> Result[Float, Error] {
  let fraction = f"{value % 1000}"
  f"{value / 1000}.{"000"[0..3 - fraction.count_chars()]}{fraction}".parse_float()
}

proc median_tenths(values: List[Int]) -> Int {
  let ordered = values |> sort()
  let middle = ordered.len() / 2
  let twice = if ordered.len() % 2 == 1 { ordered[middle] * 2 } else { ordered[middle - 1] + ordered[middle] }
  (twice + 100) / 200
}

proc summary(row: workload.Row, samples: Samples) -> Summary {
  let wall = samples.wall |> sort()
  let ordered = samples.maxrss |> sort()
  let largest = ordered[ordered.len() - 1]
  Summary(name: workload.row_name(row), journey: workload.journey(row), rounds: wall.len(), wall_median: median_tenths(wall),
          wall_min: (wall[0] + 50) / 100, wall_max: (wall[wall.len() - 1] + 50) / 100, cpu_median: median_tenths(samples.cpu),
          maxrss: (largest * 10 + 524288) / 1048576)
}

proc render(rows: List[Summary]) -> Str {
  var lines = [pad_right("workload", 30) + " " + pad_left("rounds", 6) + " " + pad_left("wall p50", 10) + " " + pad_left("wall range", 19) + " " +
               pad_left("cpu p50", 10) + " " + pad_left("max rss", 9)]
  for row in rows {
    let spread = f"{tenths(row.wall_min)}-{tenths(row.wall_max)} ms"
    lines = lines.push(pad_right(row.name, 30) + " " + pad_left(f"{row.rounds}", 6) + " " + pad_left(tenths(row.wall_median) + " ms", 10) + " " +
                       pad_left(spread, 19) + " " + pad_left(tenths(row.cpu_median) + " ms", 10) + " " + pad_left(tenths(row.maxrss) + " MiB", 9))
  }
  lines.join(separator: "\n")
}

proc rotated(rows: List[workload.Row], index: Int) -> List[workload.Row] {
  let shift = index % rows.len()
  rows[shift..] + rows[0..shift]
}

proc timed(f: workload.Fixture, row: workload.Row, stage: Str) -> Result[workload.Outcome, Error] {
  let prepared = workload.prepare(f, row)?
  let outcome = workload.measure(f, prepared.call)?
  match workload.validate(f, row, prepared, outcome) {
    Ok(_) => Ok(outcome)
    Err(failure) => Err(oracle.BenchError.Invalid(f"{workload.row_name(row)} {stage}: {failure.message}"))
  }
}

proc bench(f: workload.Fixture, selected: List[workload.Row], rounds: Int, warm: List[workload.Row]) -> Result[Map[Samples], Error] {
  for row in warm { let _ = timed(f, row, "warm-up")? }
  var samples: Map[Samples] = {}
  for row in selected { samples = samples.set(workload.row_name(row), Samples(wall: [], cpu: [], maxrss: [])) }
  for index in range(0, rounds) {
    for row in rotated(selected, index) {
      let outcome = timed(f, row, f"round {index + 1}")?
      let name = workload.row_name(row)
      let held = samples.get(name)?
      samples = samples.set(name, Samples(wall: held.wall.push(outcome.wall_us), cpu: held.cpu.push(outcome.cpu_us), maxrss: held.maxrss.push(outcome.maxrss)))
    }
  }
  Ok(samples)
}

proc load_average() -> List[Str] {
  let report = (run.text uptime).trim()
  let at = report.find("load average")
  if at == null { return [] }
  let start = at ?? 0
  let rest = report[start..]
  let colon = rest.find(":")
  if colon == null { return [] }
  let colon_at = colon ?? 0
  [part for part in rest[colon_at + 1..].replace(",", with: " ").words()]
}

proc drive(root: Path, options: Options, scratch: Path) -> Result[Int, Error] {
  var candidate: workload.Candidate? = null
  if let given = options.binary {
    candidate = workload.Candidate(binary: Path(given), buildlib: Path(options.buildlib ?? ""))
  }
  let f = workload.fixture(root, scratch, candidate, options.cache)?
  if options.list {
    for row in workload.ROWS { print f"{pad_right(workload.row_name(row), 14)} {workload.journey(row)}" }
    return Ok(0)
  }
  var unknown: List[Str] = []
  let known = [workload.row_name(row) for row in workload.ROWS]
  for name in options.only {
    if name not in known { unknown = unknown.push(name) }
  }
  if !unknown.is_empty() {
    eprint (USAGE + f"bench.sh: error: unknown workload: {(unknown |> sort()).join(separator: ", ")}")
    return Ok(2)
  }
  let selected = [row for row in workload.ROWS if options.only.is_empty() or workload.row_name(row) in options.only]
  if options.experiment and selected.len() != 1 {
    eprint (USAGE + "bench.sh: error: --experiment requires exactly one workload")
    return Ok(2)
  }
  let warm = if options.cache == workload.Hit { [row for row in selected if workload.row_name(row).ends_with(".xsh")] } else { [] }
  let samples = match bench(f, selected, options.rounds, warm) {
    Ok(found) => found
    Err(failure) => {
      eprint f"bench: invalid run: {failure.message}"
      return Ok(1)
    }
  }
  let host = (run.text uname -n).trim()
  let cpus = (run.text getconf _NPROCESSORS_ONLN).trim().parse_int()?
  if options.experiment {
    let held = samples.get(workload.row_name(selected[0]))?
    print (json.encode({metrics: {wall_ms: milli(held.wall[0])?, cpu_ms: milli(held.cpu[0])?, maxrss_mib: as_float((held.maxrss[0] * 10 + 524288) / 1048576)?},
                        cases: [workload.row_name(selected[0])], outputs: {host: host, cpus: cpus}})?)
    return Ok(0)
  }
  var rows: List[Summary] = []
  for row in selected { rows = rows.push(summary(row, samples.get(workload.row_name(row))?)) }
  let runtime = options.binary ?? "bootstrap/xsh-runtime.lock"
  let load = load_average()
  if options.as_json {
    var table: List[Any] = []
    for row in rows {
      table = table.push({name: row.name, journey: row.journey, rounds: row.rounds, wall_median_ms: as_float(row.wall_median)?, wall_min_ms: as_float(row.wall_min)?,
                          wall_max_ms: as_float(row.wall_max)?, cpu_median_ms: as_float(row.cpu_median)?, maxrss_mib: as_float(row.maxrss)?})
    }
    print (json.encode({schema: 1, host: host, cpus: cpus, load: [part.parse_float()? for part in load], xsh: runtime, xsh_prepared: cache_name(options.cache), workloads: table}, pretty: true)?)
  } else {
    print (render(rows))
    print f"xsh runtime: {runtime}; prepared-program cache: {cache_name(options.cache)}"
    print f"load average at end: {load.join(separator: " ")}; {cpus} CPUs"
  }
  Ok(0)
}

let root = Path(args[0])
match parse(args[1..]) {
  Show(text) => {
    print (text)
    exit 0
  }
  Usage(message) => {
    eprint (USAGE + f"bench.sh: error: {message}")
    exit 2
  }
  Run(options) => {
    let base = if let given = options.work { Path(given) } else { fp"{root}/.work/bench" }
    base.mkdir(true)?
    let work = base.resolve()?
    let scratch = fp"{work}/run-{process.current_pid()?}-{time.now()}"
    scratch.mkdir()?
    let code = match drive(root, options, scratch) {
      Ok(status) => status
      Err(failure) => {
        eprint f"bench: {failure.message}"
        1
      }
    }
    if options.keep {
      eprint f"fixture kept: {scratch}"
    } else {
      scratch.remove(missing_ok: true)?
    }
    exit code
  }
}
