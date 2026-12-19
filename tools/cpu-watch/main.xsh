#! Watch the whole host for runaway CPU use, not just the trees a guard owns.

use cpu_guard

const STOPPED = 124
const FAILED = 125
const USAGE = "usage: cpu-watch [-h] {once,status} [--cores N] [--interval S] [--kill] [--allow NAME] [--state-dir DIR]"
const OPTIONS = ["--cores", "--interval", "--kill", "--allow", "--state-dir", "--help"]
const NEGATIVE_NUMBER = rx"^-(\d+|\d*\.\d+)$"
const HELP = """
usage: cpu-watch [-h] {once,status} [--cores N] [--interval S] [--kill] [--allow NAME] [--state-dir DIR]

Watch the whole host for runaway CPU use, not just the trees a guard owns.

cpu-guard watches one command tree while it lives; cpu-slot watches a CPU
budget. Neither sees a process whose parent has died. cpu-watch samples the
whole host and remembers, between samples, how long each process has held a
high rate. It is the backstop for the orphaned spinner: a headless browser
left at eight cores after its parent exited.

once      take one sample, update state, report findings
status    show the latest snapshot and recent incidents

positional arguments:
  {once,status}  action

options:
  -h, --help     show this help message and exit
  --cores N      host core count for scaling thresholds (default: the host's)
  --interval S   expected seconds since the previous sample (default: 60)
  --kill         stop `act` findings (orphans only); report-only without it
  --allow NAME   exempt a command prefix; repeatable. Built-in exemptions:
                 qemu-system, systemd, cpu-watch itself. Config file
                 ${XDG_CONFIG_HOME:-~/.config}/cpu-watch/allow, one prefix per line
  --state-dir DIR  state directory (default ${XDG_STATE_HOME:-~/.local/state}/cpu-watch)

Tiers, all sustained over consecutive samples:
  observe  >= 2 cores for 1 minute
  warn     >= 4 cores or 1/8 of the host for 5 minutes
  act      >= 2 cores or 1/16 of the host for 10 minutes, orphaned (ppid 1)
           and older than 15 minutes

Report-only is the default: findings go to stderr and incidents.jsonl, and
once exits 1 when anything was found. With --kill, act findings get SIGTERM,
then SIGKILL after the grace period. A finding is re-reported only when its
tier changes, so a steady runaway does not spam the journal.

Examples:
  cpu-watch once
  cpu-watch once --kill
  cpu-watch status

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""

error WatchError = Usage(message: Str) | Failed(message: Str)
error CliError = Usage(message: Str)

type Options = {action: Str, help: Bool, cores: Float?, interval: Float, kill: Bool, allow: List[Str], state_dir: Str?}
type Loaded = {snapshot: cpu_guard.HostSnapshot, broken: Bool}
type Saved = {snapshot: cpu_guard.HostSnapshot, had_previous: Bool}

const DEFAULT_ALLOW = ["qemu-system", "systemd", "cpu-watch"]
const AGE_FLOOR = 900.0
const GRACE = 30.0
const EMPTY_SNAPSHOT = cpu_guard.HostSnapshot(at: 0.0, previous: {}, first_seen: {}, streaks: {}, rates: {}, reported: {})

pure seconds(value: Float) -> Duration {
  let capped = if value > 1000000.0 { 1000000.0 } else { value }
  time.millis((capped * 1000.0).round() ?? 0)
}

pure is_option(word: Str) -> Bool {
  word.starts_with("-") and word.byte_len() > 1 and NEGATIVE_NUMBER.find(word).len() == 0
}

pure number(option: Str, text: Str) -> Result[Float, CliError] {
  match text.parse_float() {
    Ok(value) => Ok(value)
    Err(_) => Err(CliError.Usage(f"argument {option}: invalid float value: '{text}'"))
  }
}

pure option_named(name: Str) -> Str? {
  if name in OPTIONS { return name }
  let matches = [option for option in OPTIONS if option.starts_with(name)]
  if matches.len() == 1 { matches[0] } else { null }
}

pure parse(argv: List[Str]) -> Result[Options, CliError] {
  var parsed = Options(action: "", help: false, cores: null, interval: 60.0, kill: false, allow: [], state_dir: null)
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    if word in ["once", "status"] {
      parsed.action = word
      index += 1
      continue
    }
    if word == "-h" or word == "--help" {
      parsed.help = true
      return Ok(parsed)
    }
    if !is_option(word) {
      return Err(CliError.Usage(f"unrecognized arguments: {word}"))
    }
    let equals = word.find("=") ?? -1
    let given = if equals < 0 { word } else { word[0..equals] }
    let inline = if equals < 0 { null } else { word[equals + 1..word.byte_len()] }
    if !given.starts_with("--") { return Err(CliError.Usage(f"unrecognized arguments: {word}")) }
    let option = option_named(given)
    if option == null { return Err(CliError.Usage(f"unrecognized arguments: {word}")) }
    if option == "--help" {
      parsed.help = true
      return Ok(parsed)
    }
    if option == "--kill" {
      if inline != null { return Err(CliError.Usage(f"argument --kill: ignored explicit argument '{inline ?? ""}'")) }
      parsed.kill = true
      index += 1
      continue
    }
    var text = inline
    if text == null {
      if index + 1 >= argv.len() or is_option(argv[index + 1]) {
        return Err(CliError.Usage(f"argument {option}: expected one argument"))
      }
      text = argv[index + 1]
      index += 1
    }
    let value = text ?? ""
    if option == "--cores" { parsed.cores = number(option, value)? }
    if option == "--interval" { parsed.interval = number(option, value)? }
    if option == "--allow" { parsed.allow += [value] }
    if option == "--state-dir" { parsed.state_dir = value }
    index += 1
  }
  if parsed.help { return Ok(parsed) }
  if parsed.action == "" {
    return Err(CliError.Usage("the following arguments are required: action"))
  }
  if (parsed.cores ?? 1.0) <= 0.0 or parsed.interval <= 0.0 {
    return Err(CliError.Usage("argument --cores and --interval must be positive"))
  }
  Ok(parsed)
}

proc base_dir() -> Result[Path, Error] {
  let configured = env.get("XDG_STATE_HOME") ?? ""
  if configured != "" { return Ok(fp"{configured}/cpu-watch") }
  let home = user.current()?.home
  Ok(fp"{home.display()}/.local/state/cpu-watch")
}

proc state_dir(options: Options) -> Result[Path, Error] {
  if options.state_dir != null { return Ok(fp"{options.state_dir ?? ""}") }
  base_dir()
}

proc config_dir() -> Result[Path, Error] {
  let configured = env.get("XDG_CONFIG_HOME") ?? ""
  if configured != "" { return Ok(fp"{configured}/cpu-watch") }
  let home = user.current()?.home
  Ok(fp"{home.display()}/.config/cpu-watch")
}

proc allow_prefixes(options: Options) -> List[Str] {
  var prefixes = DEFAULT_ALLOW + options.allow
  match config_dir() {
    Ok(dir) => match fp"{dir}/allow".read_text() {
      Ok(text) => for line in text.lines() {
        let prefix = line.trim()
        if prefix != "" and !prefix.starts_with("#") { prefixes += [prefix] }
      }
      Err(_) => {}
    }
    Err(_) => {}
  }
  prefixes
}

pure float_of(cell: Any) -> Float? {
  match cell.require(Float) {
    Ok(value) => value
    Err(_) => match cell.require(Int) {
      Ok(value) => value.float()
      Err(_) => null
    }
  }
}

pure string_of(cell: Any) -> Str? {
  match cell.require(Str) {
    Ok(value) => value
    Err(_) => null
  }
}

proc snapshot_from_json(text: Str) -> Result[cpu_guard.HostSnapshot, Error] {
  let value = json.decode(text)?
  let map = value.require(Map[Any])?
  var previous: Map[Float] = {}
  var first_seen: Map[Float] = {}
  var streaks: Map[Float] = {}
  var rates: Map[Float] = {}
  var reported: Map[Str] = {}
  for field in ["previous", "first_seen", "streaks", "rates"] {
    let table = json.get(map, [field], {}).require(Map[Any])?
    for {key, value: cell} in table {
      let number = float_of(cell)
      if number != null {
        if field == "previous" { previous[key] = number ?? 0.0 }
        if field == "first_seen" { first_seen[key] = number ?? 0.0 }
        if field == "streaks" { streaks[key] = number ?? 0.0 }
        if field == "rates" { rates[key] = number ?? 0.0 }
      }
    }
  }
  let reported_table = json.get(map, ["reported"], {}).require(Map[Any])?
  for {key, value: cell} in reported_table {
    let tier = string_of(cell)
    if tier != null { reported[key] = tier ?? "" }
  }
  Ok(cpu_guard.HostSnapshot(at: float_of(json.get(map, ["at"], 0)) ?? 0.0, previous: previous, first_seen: first_seen,
                           streaks: streaks, rates: rates, reported: reported))
}

proc load_snapshot(dir: Path) -> Loaded {
  match fp"{dir}/snapshot.json".read_text() {
    Ok(text) => match snapshot_from_json(text) {
      Ok(snapshot) => Loaded(snapshot: snapshot, broken: false)
      Err(_) => Loaded(snapshot: EMPTY_SNAPSHOT, broken: true)
    }
    Err(_) => Loaded(snapshot: EMPTY_SNAPSHOT, broken: false)
  }
}

proc save_snapshot(dir: Path, snapshot: cpu_guard.HostSnapshot) -> Result[Unit, Error] {
  let record = {
    "at": snapshot.at,
    "previous": {key: value for {key, value} in snapshot.previous},
    "first_seen": {key: value for {key, value} in snapshot.first_seen},
    "streaks": {key: value for {key, value} in snapshot.streaks},
    "rates": {key: value for {key, value} in snapshot.rates},
    "reported": {key: value for {key, value} in snapshot.reported},
  }
  fp"{dir}/snapshot.json".write(json.encode(record, pretty: true)? + "\n")?
  Ok()
}

proc append_incident(dir: Path, entry: Str) -> Result[Unit, Error] {
  let location = fp"{dir}/incidents.jsonl"
  match location.read_text() {
    Ok(existing) => location.write(existing + entry + "\n")?
    Err(_) => location.write(entry + "\n")?
  }
  Ok()
}

pure fixed(value: Float, digits: Int) -> Result[Str, Error] {
  value.format_number("f", digits)
}

proc finding_line(finding: cpu_guard.HostFinding) -> Result[Str, Error] {
  let age = if finding.age != null { f", age {fixed(finding.age ?? 0.0, 0)?}s" } else { "" }
  Ok(f"cpu-watch: {finding.tier} pid {finding.pid} ({finding.rate.format_number("f", 1)?} cores for {fixed(finding.streak, 0)?}s{age}): {cpu_guard.clip(finding.command, 160)?}")
}

proc record_findings(dir: Path, report: cpu_guard.HostReport, previous: cpu_guard.HostSnapshot) -> Result[Unit, Error] {
  for finding in report.findings {
    let key = f"{finding.pid} {finding.start}"
    let old = previous.reported.get(key)
    if old == finding.tier { continue }
    eprint (finding_line(finding)?) + "\n"
    let entry = json.encode({
      "at": report.snapshot.at,
      "tier": finding.tier,
      "pid": finding.pid,
      "ppid": finding.ppid,
      "rate": finding.rate,
      "streak": finding.streak,
      "age": finding.age,
      "start": finding.start,
      "command": cpu_guard.clip(finding.command, 160)?,
    })?
    append_incident(dir, entry)?
  }
  Ok()
}

proc stop_finding(finding: cpu_guard.HostFinding) -> Result[Unit, Error] {
  let _ = process.kill(finding.pid, "TERM")
  let deadline = time.monotonic()? + seconds(GRACE) / 1ms * 1000000
  while time.monotonic()? < deadline {
    match process.kill(finding.pid, "0") {
      Err(_) => return Ok()
      Ok(_) => {}
    }
    time.sleep(100ms)?
  }
  let _ = process.kill(finding.pid, "KILL")
  Ok()
}

proc boot_time() -> Float? {
  if !p"/proc/stat".exists() ?? false { return null }
  match p"/proc/stat".read_text() {
    Ok(text) => {
      for line in text.lines() {
        if line.starts_with("btime ") {
          return line.fields()[1].parse_int()?.float()
        }
      }
      null
    }
    Err(_) => null
  }
}

proc run_once(options: Options) -> Result[Int, Error] {
  let dir = state_dir(options)?
  dir.mkdir(parents: true)?
  let lock_path = fp"{dir}/snapshot.lock"
  if !lock_path.exists()? { lock_path.write("", mode: 0o600)? }
  let lock = match fs.lock(lock_path, nonblocking: false) {
    Ok(held) => held
    Err(problem) => Err(WatchError.Failed(f"cannot lock state: {problem.message}"))
  }
  let result = do_once(options, dir)
  let _ = fs.unlock(lock)
  result
}

proc do_once(options: Options, dir: Path) -> Result[Int, Error] {
  let ticks = if p"/proc/self/stat".exists()? { cpu_guard.clock_ticks() } else { 100 }
  let host_cores = options.cores ?? cpu.count().float()
  let thresholds = cpu_guard.host_thresholds(host_cores)
  var loaded = load_snapshot(dir)
  if loaded.snapshot.at != 0.0 and time.now().float() / 1000.0 - loaded.snapshot.at > options.interval * 10.0 {
    loaded = Loaded(snapshot: EMPTY_SNAPSHOT, broken: loaded.broken)
  }
  let sample = cpu_guard.sample(ticks)?
  let rows = [row for {key: _, value: row} in sample]
  let report = cpu_guard.host_observe(loaded.snapshot, time.now().float() / 1000.0, rows, thresholds, ticks,
                                      boot_time(), AGE_FLOOR, process.current_pid()?, allow_prefixes(options))?
  save_snapshot(dir, report.snapshot)?
  if loaded.broken {
    eprint "cpu-watch: previous snapshot was unreadable; starting fresh"
  }
  record_findings(dir, report, loaded.snapshot)?
  if options.kill {
    for finding in report.findings {
      if finding.tier == "act" { stop_finding(finding)? }
    }
  }
  if report.findings.len() > 0 { return Ok(1) }
  Ok(0)
}

proc run_status(options: Options) -> Result[Int, Error] {
  let dir = state_dir(options)?
  let loaded = load_snapshot(dir)
  if loaded.snapshot.at == 0.0 {
    print "cpu-watch: no snapshot yet"
    return Ok(0)
  }
  print f"cpu-watch: last sample {loaded.snapshot.at} ({loaded.snapshot.previous.len()} processes tracked)"
  if loaded.snapshot.rates.len() > 0 {
    var hot: List[Str] = []
    for {key, value: rate} in loaded.snapshot.rates {
      if rate >= 1.0 { hot += [f"  {key} {rate.format_number("f", 2)?} cores"] }
    }
    hot = hot.sorted()
    for line in hot { print line }
  }
  Ok(0)
}

proc run_cli(argv: List[Str]) -> Int {
  if argv.len() == 0 {
    print $HELP
    return 0
  }
  match parse(argv) {
    Ok(options) => {
      if options.help {
        print $HELP
        return 0
      }
      match options.action {
        "once" => match run_once(options) {
          Ok(code) => code
          Err(problem) => { eprint f"cpu-watch: {problem.message}"; FAILED }
        }
        "status" => match run_status(options) {
          Ok(code) => code
          Err(problem) => { eprint f"cpu-watch: {problem.message}"; FAILED }
        }
        else => 2
      }
    }
    Err(problem) => {
      eprint $USAGE
      eprint f"cpu-watch: error: {problem.message}"
      2
    }
  }
}

exit run_cli(args)
