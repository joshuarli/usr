##! Report macOS memory pressure and list safe kill and removal candidates.

const PAGE_MB = 16384.0 / 1048576.0
const PROTECTED_HINTS = ["python-build", "perf.py", "bench.py", "stage-perf"]
const COMMAND_TIMEOUT = 15s
const USAGE = "usage: macos-free-memory [--top N] [--apply]"
const HELP = """
Usage: macos-free-memory [--top N] [--apply]
Report memory pressure and potential process removal candidates.
  --top N     Number of processes to list in each top table (default: 12).
  --apply     Send SIGINT to selected high-confidence candidates.
  -h, --help  Show this help.
Examples:
  macos-free-memory --top 20
  macos-free-memory --apply
"""
const VM_LINE = rx"^(.+?):\s+(\d+)"
const TOP_LINE = rx"^\s*\d+\s+\S+"
# top marks a size that changed since it started with + or -.
const SIZE_TOKEN = rx"^(0B|\d+(?:\.\d+)?[KMG])[+-]?$"
const SIZE_PARTS = rx"^([\d.]+)([KMG])[+-]?$"
const PS_LINE = rx"^\s*(\d+)\s+(\d+)\s+(\S+)\s+(.*)"
const MEMSIZE = rx"hw\.memsize:\s*(\d+)"
const PROGRAM_NAME = rx"[^/]+$"
const BASE_NAME = rx"^[^@\s]*"
const CLIP_300 = rx"^.{0,300}"
const CLIP_120 = rx"^.{0,120}"
const CLIP_110 = rx"^.{0,110}"
const CLIP_80 = rx"^.{0,80}"

error ReportError = Usage

type Vm = {total_mb: Float, free_mb: Float, wired_mb: Float, active_mb: Float, inactive_mb: Float, compressor_mb: Float, stored_mb: Float}
type Top = {pid: Int, cmd: Str, mem_mb: Float, cmprs_mb: Float}
type Task = {pid: Int, rss_kb: Int, etime: Str, args: Str, protected: Bool}
type Target = {pid: Int, args: Str, expect: Str, label: Str}
type Pair = {what: Str, fix: Str}
type Plan = {first: List[Target], late: List[Target]}
type Options = {help: Bool, top: Int, apply: Bool, usage: Bool}

pure search_path(current: Str) -> Str {
  var joined = current
  for entry in ["/opt/homebrew/bin", "/usr/local/bin"] {
    if !(entry in joined) { joined = entry + ":" + joined }
  }
  joined
}

let SEARCH = search_path(env.get("PATH") ?? "")

proc capture(argv: List[Str]) -> Str {
  match try run.capture --text --timeout=COMMAND_TIMEOUT PATH=(SEARCH) @argv {
    Ok(done) => done.stdout
    Err(_) => ""
  }
}

proc installed(name: Str) -> Bool {
  let found = env ({PATH: SEARCH}) { process.which(name) is Ok(_) }
  found ?? false
}

pure fixed0(value: Float) -> Str {
  let floor = value.floor() ?? 0
  let rest = value - floor.float()
  let whole = if rest > 0.5 or (rest == 0.5 and floor % 2 == 1) { floor + 1 } else { floor }
  f"{whole}"
}

pure fixed1(value: Float) -> Str {
  let scaled = value * 10.0
  let floor = scaled.floor() ?? 0
  let rest = scaled - floor.float()
  let whole = if rest > 0.5 or (rest == 0.5 and floor % 2 == 1) { floor + 1 } else { floor }
  f"{whole / 10}.{whole % 10}"
}

pure clip(text: Str, limit: Regex) -> Str {
  let found = limit.find(text)
  if found.len() == 0 { text } else { text.byte_slice(found[0].start, length: found[0].end - found[0].start) }
}

pure parse_size(token: Str) -> Float {
  let trimmed = token.trim()
  if trimmed in ["0B", "0", "-", "N/A"] { return 0.0 }
  if SIZE_PARTS.find(trimmed).len() == 0 { return 0.0 }
  let parts = SIZE_PARTS.captures(trimmed)
  let value = parts[1].parse_float() ?? 0.0
  if parts[2] == "K" { value / 1024.0 } else if parts[2] == "G" { value * 1024.0 } else { value }
}

pure is_protected(args: Str) -> Bool {
  let lowered = args.lower()
  [hint for hint in PROTECTED_HINTS if hint in lowered].len() > 0
}

pure number(stats: Map[Float], key: Str) -> Float {
  if key in stats { stats[key] } else { 0.0 }
}

proc vm_summary() -> Vm {
  var stats: Map[Float] = {}
  for line in capture(["vm_stat"]).lines() {
    if VM_LINE.find(line).len() == 0 { continue }
    let parts = VM_LINE.captures(line)
    var key = parts[1].trim()
    if key.starts_with("\"") { key = key[1..key.byte_len()] }
    if key.ends_with("\"") { key = key[0..key.byte_len() - 1] }
    stats[key] = parts[2].parse_float() ?? 0.0
  }
  var total = 0.0
  let sizes = MEMSIZE.captures(capture(["sysctl", "hw.memsize"]))
  if sizes.len() > 1 { total = (sizes[1].parse_int() ?? 0).float() / 1048576.0 }
  Vm(total_mb: total, free_mb: number(stats, "Pages free") * PAGE_MB, wired_mb: number(stats, "Pages wired down") * PAGE_MB,
     active_mb: number(stats, "Pages active") * PAGE_MB, inactive_mb: number(stats, "Pages inactive") * PAGE_MB,
     compressor_mb: number(stats, "Pages occupied by compressor") * PAGE_MB, stored_mb: number(stats, "Pages stored in compressor") * PAGE_MB)
}

proc top_table(sort_key: Str, count: Int) -> List[Top] {
  var rows: List[Top] = []
  for line in capture(["top", "-l", "1", "-s", "0", "-o", sort_key, "-n", f"{count}"]).lines() {
    if TOP_LINE.find(line).len() == 0 { continue }
    let parts = line.fields()
    if parts.len() < 12 { continue }
    guard let pid = parts[0].parse_int() else { continue }
    let sizes = [part for part in parts if SIZE_TOKEN.find(part).len() > 0]
    if sizes.len() < 3 { continue }
    rows += [Top(pid: pid, cmd: parts[1], mem_mb: parse_size(sizes[0]), cmprs_mb: parse_size(sizes[2]))]
  }
  rows
}

proc ps_table() -> List[Task] {
  var rows: List[Task] = []
  for line in capture(["ps", "ax", "-o", "pid=,rss=,etime=,args="]).lines() {
    if PS_LINE.find(line).len() == 0 { continue }
    let parts = PS_LINE.captures(line)
    let args = clip(parts[4], CLIP_300)
    rows += [Task(pid: parts[1].parse_int() ?? 0, rss_kb: parts[2].parse_int() ?? 0, etime: parts[3], args: args, protected: is_protected(args))]
  }
  rows |> sort-by(desc: true) .rss_kb
}

pure rss_mb(task: Task) -> Float {
  task.rss_kb.float() / 1024.0
}

# Whether a command line runs this program, itself or through node or bun. A name elsewhere on the
# line, such as a file being edited, doesn't count.
pure runs(command: Str, program: Str) -> Bool {
  let names = [base_program(word) for word in command.fields()]
  if names.len() == 0 { return false }
  if names[0] in [program, "." + program] { return true }
  names.len() > 1 and names[0] in ["node", "bun"] and names[1] in [program, "." + program]
}

pure base_program(word: Str) -> Str {
  let found = PROGRAM_NAME.find(word)
  if found.len() == 0 { "" } else { word.byte_slice(found[0].start, length: found[0].end - found[0].start).lower() }
}

pure running(rows: List[Task], program: Str) -> List[Task] {
  [row for row in rows if runs(row.args, program)]
}

pure serves(task: Task) -> Bool {
  "serve" in task.args.fields()
}

pure find_procs(rows: List[Task], needles: List[Str]) -> List[Task] {
  [row for row in rows if [needle for needle in needles if needle in row.args.lower()].len() == needles.len()]
}

pure take(length: Int, count: Int) -> Int {
  if count >= 0 { if count < length { count } else { length } } else if length + count > 0 { length + count } else { 0 }
}

proc own_chain() -> List[Int] {
  let first = process.current_pid() ?? 0
  var chain = [first]
  var pid = first
  for _ in range(16) {
    guard let parent = capture(["ps", "-o", "ppid=", "-p", f"{pid}"]).trim().parse_int() else { break }
    if parent <= 1 or parent in chain { break }
    chain += [parent]
    pid = parent
  }
  chain
}

proc live_args(pid: Int) -> Str {
  capture(["ps", "-o", "args=", "-p", f"{pid}"]).trim()
}

proc sigint_one(pid: Int, expect: Str) -> Result[Str, Error] {
  let current = live_args(pid)
  if current == "" { return Ok(f"PID {pid}: already gone") }
  if !runs(current, expect) { return Ok(f"PID {pid}: skipped, command changed ({clip(current, CLIP_80)})") }
  if is_protected(current) { return Ok(f"PID {pid}: skipped, protected ({clip(current, CLIP_80)})") }
  match process.kill(pid, "INT") {
    Ok(_) => {}
    Err(is PermissionDenied) => return Ok(f"PID {pid}: signal failed ([Errno 1] Operation not permitted)")
    Err(_) => return Ok(f"PID {pid}: signal failed ([Errno 3] No such process)")
  }
  time.sleep(2s)?
  if live_args(pid) != "" { return Ok(f"PID {pid}: SIGINT sent, still running (left alone)") }
  Ok(f"PID {pid}: SIGINT sent, exited")
}

proc apply_targets(procs: List[Task]) -> Plan {
  let own = own_chain()
  var late: List[Target] = []
  var first: List[Target] = []
  for task in [task for task in running(procs, "opencode") if serves(task)] {
    let target = Target(pid: task.pid, args: task.args, expect: "opencode", label: "opencode serve")
    if task.pid in own { late += [target] } else { first += [target] }
  }
  for task in running(procs, "opencode") {
    if serves(task) or task.pid in own { continue }
    first += [Target(pid: task.pid, args: task.args, expect: "opencode", label: "opencode")]
  }
  if !installed("watchman") {
    for task in running(procs, "watchman") {
      if "--foreground" in task.args.fields() and !(task.pid in own) {
        first += [Target(pid: task.pid, args: task.args, expect: "watchman", label: "stale watchman")]
      }
    }
  }
  Plan(first: first, late: late)
}

pure text_of(value: Any, fallback: Str) -> Str {
  match value.require(Str) {
    Ok(text) => text
    else => match value.require(Int) {
      Ok(number) => f"{number}"
      else => match value.require(Float) {
        Ok(number) => f"{number}"
        else => fallback
      }
    }
  }
}

pure kilobytes(value: Any) -> Float {
  match value.require(Int) {
    Ok(number) => number.float()
    else => value.require(Float) ?? 0.0
  }
}

proc ctrs_status(procs: List[Task], total_mb: Float) -> Str {
  var lines: List[Str] = []
  var state: Any = {}
  var running = false
  let raw = capture(["ctrs", "status", "--json"]).trim()
  if raw != "" {
    match json.decode(raw) {
      Ok(parsed) => {
        state = parsed
        running = json.get(parsed, ["running"], false).require(Bool) ?? false
      }
      Err(_) => {}
    }
  }
  if running {
    let rss = kilobytes(json.get(state, ["rss_kb"], 0)) / 1024.0
    lines += [f"engine: running (pid {text_of(json.get(state, ["pid"], "?"), "None")}, uptime {text_of(json.get(state, ["uptime_secs"], "?"), "None")}s, rss {fixed0(rss)}M)"]
    let socket = json.get(state, ["socket"], null)
    if socket != null and text_of(socket, "") != "" { lines += [f"socket: {text_of(socket, "")}"] }
  } else {
    lines += ["engine: stopped or ctrs status unavailable"]
  }
  let info = capture(["ctrs", "info", "--format", "{{.MemTotal}} {{.NCPU}}"]).fields()
  if info.len() == 2 {
    let memory = info[0].parse_int()
    let cpus = info[1].parse_int()
    if memory is Ok(_) and cpus is Ok(_) {
      let mib = (memory ?? 0).float() / 1048576.0
      if mib != 0.0 {
        lines += [f"vm ceiling: {fixed1(mib / 1024.0)}G ({cpus ?? 0} CPUs)"]
        if total_mb != 0.0 and mib / total_mb > 0.5 {
          lines += [f"WARN: ceiling is >50% of {fixed0(total_mb / 1024.0)}G phys; lower with CTRS_MEMORY_MIB or ~/.local/share/ctrs/vm.json"]
        }
      }
    }
  }
  let matched = [task for task in procs if ("ctrs daemon" in task.args.lower() or "Virtualization.VirtualMachine" in task.args) and !("macos-free-memory" in task.args)]
  if matched.len() > 0 {
    var held = 0.0
    for task in matched { held += rss_mb(task) }
    lines += [f"procs: {matched.len()} holding {fixed0(held)}M RSS"]
    let largest = matched |> sort-by(desc: true) .rss_kb
    for task in largest[0..take(largest.len(), 5)] {
      lines += [f"  PID {task.pid} {fixed0(rss_mb(task))}M {clip(task.args, CLIP_120)}"]
    }
  } else {
    lines += ["procs: none running"]
  }
  let running_names = capture(["ctrs", "ps", "--format", "{{.Names}} {{.Image}}"]).trim()
  let stopped = capture(["ctrs", "ps", "-a", "--filter", "status=exited", "--format", "{{.Names}} {{.Image}}"]).trim()
  lines += ["containers (running): " + (if running_names == "" { "none" } else { running_names })]
  if stopped != "" { lines += ["containers (stopped): " + stopped.replace("\n", with: ", ")] }
  [f"  {line}" for line in lines].join("\n")
}

proc brew_services_status(procs: List[Task]) -> Str {
  if !installed("brew") { return "  brew not found" }
  let raw = capture(["brew", "services", "list"]).trim()
  if raw == "" { return "  no output from `brew services list`" }
  let listing = raw.lines()
  var lines = [f"  {line}" for line in listing]
  var started: List[Str] = []
  for line in listing[1..listing.len()] {
    let parts = line.fields()
    if parts.len() >= 2 and parts[1] in ["started", "running"] { started += [parts[0]] }
  }
  for name in started {
    let base = clip_name(name)
    let matched = [task for task in procs if base in task.args.lower()]
    var held = 0.0
    for task in matched { held += rss_mb(task) }
    lines += [f"  {name}: {matched.len()} procs, {fixed0(held)}M RSS # brew services stop {name}"]
    let largest = matched |> sort-by(desc: true) .rss_kb
    for task in largest[0..take(largest.len(), 3)] {
      lines += [f"    PID {task.pid} {fixed0(rss_mb(task))}M {clip(task.args, CLIP_110)}"]
    }
  }
  lines.join("\n")
}

pure clip_name(name: Str) -> Str {
  let found = BASE_NAME.find(name)
  if found.len() == 0 { "" } else { name.byte_slice(found[0].start, length: found[0].end - found[0].start) }
}

proc watchman_status(procs: List[Task]) -> Str {
  let daemons = [task for task in running(procs, "watchman") if task.args.ends_with("/watchman") or "--foreground" in task.args.fields()]
  if daemons.len() == 0 and capture(["pgrep", "-x", "watchman"]).trim() == "" { return "  not running" }
  if !installed("watchman") {
    let ids = [f"{task.pid}" for task in daemons].join(", ")
    let pids = if ids == "" { "unknown" } else { ids }
    return f"  stale daemon still alive (PID {pids}) but client binary is gone; kill {pids}"
  }
  let raw = capture(["watchman", "watch-list"])
  match json.decode(raw) {
    Ok(listing) => {
      let roots = json.get(listing, ["roots"], null).require(List[Str])
      match roots {
        Ok(names) => f"  running, watches: {if names.len() == 0 { "none" } else { names.join(", ") }}"
        Err(_) => "  running (watch-list unreadable)"
      }
    }
    Err(_) => "  running (watch-list unreadable)"
  }
}

pure parse(argv: List[Str]) -> Options {
  var options = Options(help: false, top: 12, apply: "--apply" in argv, usage: false)
  if "-h" in argv or "--help" in argv {
    options.help = true
    return options
  }
  let index = [position for position in range(argv.len()) if argv[position] == "--top"]
  for position in range(argv.len()) {
    let value = position > 0 and argv[position - 1] == "--top"
    if argv[position] not in ["--top", "--apply"] and !value { options.usage = true }
  }
  if index.len() > 0 {
    let at = index[0]
    if at + 1 >= argv.len() { options.usage = true } else {
      match argv[at + 1].trim().parse_int() {
        Ok(value) => options.top = value
        Err(_) => options.usage = true
      }
    }
  }
  options
}

proc report(options: Options) -> Result[Int, Error] {
  let vm = vm_summary()
  print "== System =="
  print f"  uptime: {capture(["uptime"]).trim()}"
  print f"  swap: {capture(["sysctl", "-n", "vm.swapusage"]).trim()}"
  if vm.total_mb != 0.0 {
    print f"  phys {fixed0(vm.total_mb / 1024.0)}G: compressor {fixed1(vm.compressor_mb / 1024.0)}G (stores {fixed1(vm.stored_mb / 1024.0)}G), wired {fixed1(vm.wired_mb / 1024.0)}G, active {fixed1(vm.active_mb / 1024.0)}G, inactive {fixed1(vm.inactive_mb / 1024.0)}G, free {fixed1(vm.free_mb / 1024.0)}G"
  }
  let wanted = if options.top > 30 { options.top } else { 30 }
  print f"\n== Top {options.top} by MEM (top -o mem) =="
  let by_mem = top_table("mem", wanted)
  for row in by_mem[0..take(by_mem.len(), options.top)] {
    print f"  {row.pid:>7} {fixed0(row.mem_mb):>7}M cmprs={fixed0(row.cmprs_mb)}M {row.cmd}"
  }
  print f"\n== Top {options.top} by compressed (top -o cmprs) =="
  let by_cmprs = top_table("cmprs", wanted)
  for row in by_cmprs[0..take(by_cmprs.len(), options.top)] {
    print f"  {row.pid:>7} cmprs={fixed0(row.cmprs_mb):>7}M mem={fixed0(row.mem_mb)}M {row.cmd}"
  }
  let procs = ps_table()
  var total = 0.0
  for task in procs { total += rss_mb(task) }
  print f"\n== Total RSS across {procs.len()} procs: {fixed1(total / 1024.0)}G =="
  print "\n== ctrs =="
  print ctrs_status(procs, vm.total_mb)
  print "\n== brew services =="
  print brew_services_status(procs)
  print "\n== watchman =="
  print watchman_status(procs)
  print "\n== Kill candidates (never python-build) =="
  var candidates: List[Pair] = []
  for task in [task for task in running(procs, "opencode") if serves(task)] {
    candidates += [Pair(what: f"opencode serve PID {task.pid} ({fixed0(rss_mb(task))}M RSS, elapsed {task.etime})",
                        fix: f"kill {task.pid}  # stop unused `opencode serve --service`, restart on demand")]
  }
  for task in running(procs, "opencode") {
    if serves(task) { continue }
    candidates += [Pair(what: f"opencode PID {task.pid} ({fixed0(rss_mb(task))}M, {task.etime})", fix: f"kill {task.pid}")]
  }
  let claude = [task for task in running(procs, "claude") if !("shell-snapshots" in task.args)]
  if claude.len() > 1 {
    let ascending = claude |> sort-by .rss_kb
    for task in ascending[1..ascending.len()] {
      candidates += [Pair(what: f"duplicate claude PID {task.pid} ({fixed0(rss_mb(task))}M, {task.etime})",
                          fix: f"kill {task.pid}  # keep one session, drop the stale one")]
    }
  } else if claude.len() == 1 {
    let task = claude[0]
    candidates += [Pair(what: f"claude PID {task.pid} ({fixed0(rss_mb(task))}M, {task.etime})", fix: f"kill {task.pid}  # only if that session is idle")]
  }
  for task in [task for task in running(procs, "codex") if "app-server" in task.args.fields()] {
    candidates += [Pair(what: f"codex app-server PID {task.pid} ({fixed0(rss_mb(task))}M)", fix: f"kill {task.pid}")]
  }
  if capture(["pgrep", "-x", "watchman"]).trim() != "" {
    candidates += [Pair(what: "watchman daemon", fix: "watchman shutdown-server  # respawns on demand")]
  }
  if find_procs(procs, ["postgres:"]).len() > 0 {
    candidates += [Pair(what: "postgres idle backends", fix: "brew services stop postgresql@18  # only if the DB is unused")]
  }
  if candidates.len() == 0 { print "  none found — pressure is diffuse (long uptime compressor)." }
  for position in range(candidates.len()) {
    print f"  {position + 1}. {candidates[position].what}\n     {candidates[position].fix}"
  }
  let guarded = [task for task in procs if task.protected]
  if guarded.len() > 0 {
    print "\n== Protected (python-build — do not kill) =="
    for task in guarded[0..take(guarded.len(), 8)] {
      print f"  {task.pid:>7} {fixed0(rss_mb(task)):>6}M {task.etime:>14} {clip(task.args, CLIP_120)}"
    }
  }
  if options.apply {
    let plan = apply_targets(procs)
    print "\n== Apply (SIGINT, high-confidence only) =="
    if plan.first.len() == 0 and plan.late.len() == 0 { print "  nothing safe to signal" }
    for target in plan.first {
      print f"  {target.label} {sigint_one(target.pid, target.expect)?}"
    }
    for target in plan.late {
      print f"  {target.label} PID {target.pid} is this session's server; signaling last"
      print f"  {target.label} {sigint_one(target.pid, target.expect)?}"
    }
    print "  done (re-run without --apply to confirm)"
  }
  print "\nNote: after ~14d uptime only a reboot fully clears the compressor."
  Ok(0)
}

proc run_cli(argv: List[Str]) -> Int {
  let options = parse(argv)
  if options.help {
    print $HELP
    return 0
  }
  if options.usage {
    eprint $USAGE
    return 2
  }
  match report(options) {
    Ok(code) => code
    Err(problem) => {
      eprint f"macos-free-memory: {problem.message}"
      1
    }
  }
}

exit run_cli(args)
