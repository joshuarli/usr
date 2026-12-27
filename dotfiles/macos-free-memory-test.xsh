use xsh_test

type World = {root: Path, bin: Path, data: Path}
type Dummy = {pid: Int, child: ProcessHandle}

let source = p".".resolve()?
let tool = fp"{source}/dotfiles/darwin/.local/bin/macos-free-memory"

const VM_STAT = """
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                               61000.
Pages active:                           1240000.
Pages inactive:                         1200000.
Pages speculative:                         4000.
Pages wired down:                        250000.
"Translation faults":                 123456789.
Pages stored in compressor:              470000.
Pages occupied by compressor:            230000.
"""
const TOP_MEM = """
Processes: 800 total
PID    COMMAND          %CPU TIME     #TH   #WQ  #PORT MEM    PURG   CMPRS  PGRP  PPID  STATE
100    com.apple.Virtua 1.0  01:00.00 10    2    50    7959M  0B     17408M 100   1     sleeping
200    rustc            0.0  00:10.00 4     1    20    2490M  0B     0B     200   1     sleeping
300    Helium           0.5  00:20.00 4     1    20    887M-  16K    34M    300   1     sleeping
400    tiny             0.0  00:00.10 1     1    5     512K   0B     12.5K  400   1     sleeping
short line
"""
const TOP_CMPRS = """
Processes: 800 total
PID    COMMAND          %CPU TIME     #TH   #WQ  #PORT MEM    PURG   CMPRS  PGRP  PPID  STATE
100    com.apple.Virtua 1.0  01:00.00 10    2    50    7989M  0B     17408M 100   1     sleeping
300    Helium           0.5  00:20.00 4     1    20    887M   16K    34M    300   1     sleeping
"""
const PS_TABLE = """
  100  9318400 01-02:03:04 /System/Library/Frameworks/Virtualization.framework/Versions/A/XPCServices/com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine
  101  1024000 02:03 /usr/local/bin/ctrs daemon --foreground
  200  2560 10:00 /usr/bin/rustc --edition=2024 src/lib.rs
  201  2560 11:00 /usr/bin/other-tie
  300  512000 00:30 opencode serve --service --port 4096
  301  256000 00:31 opencode pane
  302  3584 05:00 /usr/bin/claude --resume
  303  1500000 06:00 /usr/bin/claude
  304  9999 07:00 /usr/bin/claude --shell-snapshots
  400  300000 08:00 codex app-server --listen
  500  1000 09:00 python-build --perf.py run
  600  140000 12:00 postgres: writer process
  700  50000 13:00 /opt/homebrew/opt/watchman/bin/watchman --foreground
  701  48000 13:00 /opt/homebrew/bin/postgres -D /opt/homebrew/var/postgresql@18
  800  1500 14:00 /usr/bin/ünïcode-bench.py éééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééé
"""
const CTRS_STATUS = """
{"running": true, "pid": 4242, "uptime_secs": 3600, "rss_kb": 22528, "socket": "/run/ctrs.sock"}
"""
const BREW_LIST = """
Name          Status  User File
postgresql@18 started josh ~/Library/LaunchAgents/x.plist
watchman      none
redis         running josh y
"""
const REPORT = """
== System ==
  uptime: 10:00  up 3 days, 1:02, 2 users, load averages: 1.00 2.00 3.00
  swap: total = 2048.00M  used = 1024.00M  free = 1024.00M  (encrypted)
  phys 48G: compressor 3.5G (stores 7.2G), wired 3.8G, active 18.9G, inactive 18.3G, free 0.9G

== Top 2 by MEM (top -o mem) ==
      100    7959M cmprs=17408M com.apple.Virtua
      200    2490M cmprs=0M rustc

== Top 2 by compressed (top -o cmprs) ==
      100 cmprs=  17408M mem=7989M com.apple.Virtua
      300 cmprs=     34M mem=887M Helium

== Total RSS across 15 procs: 12.6G ==

== ctrs ==
  engine: running (pid 4242, uptime 3600s, rss 22M)
  socket: /run/ctrs.sock
  vm ceiling: 16.0G (4 CPUs)
  procs: 2 holding 10100M RSS
    PID 100 9100M /System/Library/Frameworks/Virtualization.framework/Versions/A/XPCServices/com.apple.Virtualization.VirtualMachine.xpc/C
    PID 101 1000M /usr/local/bin/ctrs daemon --foreground
  containers (running): web nginx
  containers (stopped): old-job alpine

== brew services ==
  Name          Status  User File
  postgresql@18 started josh ~/Library/LaunchAgents/x.plist
  watchman      none
  redis         running josh y
  postgresql@18: 1 procs, 47M RSS # brew services stop postgresql@18
    PID 701 47M /opt/homebrew/bin/postgres -D /opt/homebrew/var/postgresql@18
  redis: 0 procs, 0M RSS # brew services stop redis

== watchman ==
  running, watches: /repo/a, /repo/b

== Kill candidates (never python-build) ==
  1. opencode serve PID 300 (500M RSS, elapsed 00:30)
     kill 300  # stop unused `opencode serve --service`, restart on demand
  2. opencode PID 301 (250M, 00:31)
     kill 301
  3. duplicate claude PID 303 (1465M, 06:00)
     kill 303  # keep one session, drop the stale one
  4. codex app-server PID 400 (293M)
     kill 400
  5. watchman daemon
     watchman shutdown-server  # respawns on demand
  6. postgres idle backends
     brew services stop postgresql@18  # only if the DB is unused

== Protected (python-build — do not kill) ==
      800      1M          14:00 /usr/bin/ünïcode-bench.py éééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééééé
      500      1M          09:00 python-build --perf.py run

Note: after ~14d uptime only a reboot fully clears the compressor.
"""

const FAKE_VM_STAT = """
cat "$FX/vm_stat.txt"
"""
const FAKE_SYSCTL = """
case "$*" in
  "-n vm.swapusage") echo "total = 2048.00M  used = 1024.00M  free = 1024.00M  (encrypted)";;
  "hw.memsize") echo "hw.memsize: 51539607552";;
esac
"""
const FAKE_UPTIME = """
echo " 10:00  up 3 days, 1:02, 2 users, load averages: 1.00 2.00 3.00"
"""
const FAKE_TOP = """
case "$*" in
  *"-o mem"*) cat "$FX/top-mem.txt";;
  *) cat "$FX/top-cmprs.txt";;
esac
"""
const FAKE_PS = """
case "$*" in
  "ax -o pid=,rss=,etime=,args=") cat "$FX/ps.txt";;
  "-o ppid= -p "*)
    pid="$4"
    if [ -f "$FX/serve.pid" ] && [ "$pid" != "$(cat "$FX/serve.pid")" ]; then cat "$FX/serve.pid"; else echo 1; fi;;
  "-o args= -p "*)
    pid="$4"
    state=$(/bin/ps -o stat= -p "$pid" 2>/dev/null)
    case "$state" in "" | Z*) exit 0;; esac
    if [ -f "$FX/changed-$pid" ]; then cat "$FX/changed-$pid"; else grep -E "^ *$pid " "$FX/ps.txt" | sed -E "s/^ *[0-9]+ +[0-9]+ +[^ ]+ +//"; fi;;
esac
"""
const FAKE_PGREP = """
[ -f "$FX/watchman-running" ] && echo 4242
exit 0
"""
const FAKE_CTRS = """
case "$1" in
  status) cat "$FX/ctrs-status.json";;
  info) echo "17179869184 4";;
  ps) case "$*" in *exited*) echo "old-job alpine";; *) echo "web nginx";; esac;;
esac
"""
const FAKE_BREW = """
cat "$FX/brew.txt"
"""
const FAKE_WATCHMAN = """
echo '{"roots": ["/repo/a", "/repo/b"]}'
"""
const HELP_LINES = ["Usage: macos-free-memory [--top N] [--apply]", "  --top N     Number of processes to list in each top table (default: 12).", "  -h, --help  Show this help."]

proc fake(world: World, name: Str, body: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(fp"{world.bin}/{name}", "#!/bin/sh\n" + body + "\n")
}

proc helpers(world: World, extra: Bool) -> Result[Unit, Error] {
  fake(world, "vm_stat", FAKE_VM_STAT)?
  fake(world, "sysctl", FAKE_SYSCTL)?
  fake(world, "uptime", FAKE_UPTIME)?
  fake(world, "top", FAKE_TOP)?
  fake(world, "ps", FAKE_PS)?
  fake(world, "pgrep", FAKE_PGREP)?
  if extra {
    fake(world, "ctrs", FAKE_CTRS)?
    fake(world, "brew", FAKE_BREW)?
    fake(world, "watchman", FAKE_WATCHMAN)?
    fp"{world.data}/watchman-running".write("")?
  }
  fp"{world.data}/vm_stat.txt".write(VM_STAT + "\n")?
  fp"{world.data}/top-mem.txt".write(TOP_MEM + "\n")?
  fp"{world.data}/top-cmprs.txt".write(TOP_CMPRS + "\n")?
  fp"{world.data}/ps.txt".write(PS_TABLE + "\n")?
  fp"{world.data}/ctrs-status.json".write(CTRS_STATUS + "\n")?
  fp"{world.data}/brew.txt".write(BREW_LIST + "\n")?
  Ok()
}

proc report(world: World, args: List[Str], limit: Duration = 60s) -> Result[xsh_test.Run, Error] {
  let search = f"{world.bin}:{world.root}/usr/local/bin:/usr/bin:/bin"
  xsh_test.exec([tool.display()] + args, source, overlay: {PATH: search, FX: world.data.display()}, limit: limit)
}

proc help_and_usage_errors(world: World) -> Result[Unit, Error] {
  for args in [["-h"], ["--help"], ["--top", "x", "-h"], ["--apply", "--help"]] {
    let result = report(world, args)?
    xsh_test.same_int(result.err, result.code, 0)?
    for line in HELP_LINES { xsh_test.has("help", result.out, line)? }
    xsh_test.same("stderr", result.err, "")?
  }
  for args in [["--top"], ["--top", "x"], ["--top", "--apply"], ["--aply"], ["--top=20"], ["20"], ["--top", "2", "3"]] {
    let result = report(world, args)?
    xsh_test.same_int(result.err, result.code, 2)?
    xsh_test.same("stderr", result.err.trim(), "usage: macos-free-memory [--top N] [--apply]")?
    xsh_test.same("stdout", result.out, "")?
  }
  Ok()
}

proc report_matches_the_recorded_python_output(world: World) -> Result[Unit, Error] {
  helpers(world, true)?
  let result = report(world, ["--top", "2"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("stdout", result.out, REPORT + "\n")?
  xsh_test.same("stderr", result.err, "")
}

proc top_count_slices_both_tables(world: World) -> Result[Unit, Error] {
  helpers(world, true)?
  let one = report(world, ["--top", "1"])?
  xsh_test.has("top 1", one.out, "== Top 1 by MEM (top -o mem) ==\n      100    7959M cmprs=17408M com.apple.Virtua\n\n")?
  xsh_test.lacks("top 1", one.out, "rustc")?
  let none = report(world, ["--top", "0"])?
  xsh_test.has("top 0", none.out, "== Top 0 by MEM (top -o mem) ==\n\n== Top 0 by compressed (top -o cmprs) ==\n\n== Total RSS")?
  let trimmed = report(world, ["--top", "-1"])?
  xsh_test.has("top -1", trimmed.out, "      200    2490M cmprs=0M rustc\n")?
  xsh_test.lacks("top -1", trimmed.out, "tiny")?
  let wide = report(world, ["--top", "40"])?
  xsh_test.has("top 40", wide.out, "      400       0M cmprs=0M tiny\n")
}

proc sizes_round_half_to_even_like_python(world: World) -> Result[Unit, Error] {
  helpers(world, true)?
  let result = report(world, ["--top", "4"])?
  xsh_test.has("512K", result.out, "      400       0M cmprs=0M tiny")?
  fp"{world.data}/ps.txt".write("  1  2560 01:00 /usr/bin/opencode serve one\n  2  3584 01:00 /usr/bin/opencode serve two\n")?
  let rows = report(world, ["--top", "1"])?
  xsh_test.has("2.5M", rows.out, "opencode serve PID 1 (2M RSS, elapsed 01:00)")?
  xsh_test.has("3.5M", rows.out, "opencode serve PID 2 (4M RSS, elapsed 01:00)")
}

proc missing_helpers_are_reported(world: World) -> Result[Unit, Error] {
  helpers(world, false)?
  let result = report(world, ["--top", "1"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.has("ctrs", result.out, "== ctrs ==\n  engine: stopped or ctrs status unavailable\n  procs: 2 holding 10100M RSS")?
  xsh_test.has("ctrs", result.out, "  containers (running): none\n")?
  xsh_test.lacks("ctrs", result.out, "containers (stopped)")?
  xsh_test.has("brew", result.out, "== brew services ==\n  brew not found\n")?
  xsh_test.has("watchman", result.out, "== watchman ==\n  stale daemon still alive (PID 700) but client binary is gone; kill 700\n")?
  xsh_test.lacks("candidates", result.out, "watchman daemon\n")
}

proc a_process_whose_size_changed_is_listed(world: World) -> Result[Unit, Error] {
  helpers(world, true)?
  let result = report(world, ["--top", "3"])?
  xsh_test.has("887M-", result.out, "      300     887M cmprs=34M Helium\n")
}

proc a_name_on_a_command_line_is_not_the_program(world: World) -> Result[Unit, Error] {
  helpers(world, false)?
  let editor = hold_dummy(world, "301.7")?
  defer { editor.child.cancel("KILL") }
  let serving = hold_dummy(world, "301.8")?
  defer { serving.child.cancel("KILL") }
  let script = hold_dummy(world, "301.9")?
  defer { script.child.cancel("KILL") }
  fp"{world.data}/ps.txt".write(f"  {editor.pid}  9000 01:00 vim /home/josh/dev/opencode/opencode.json\n  {serving.pid}  8000 01:00 tail -f opencode/serve.log\n  {script.pid}  7000 01:00 node /opt/homebrew/bin/opencode observe\n  12  6000 01:00 vim CLAUDE.md .claude/settings.json\n  13  5000 01:00 less codex/app-server.md\n  14  4000 01:00 rg watchman --foreground\n")?
  let result = report(world, ["--top", "1", "--apply"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.has("candidates", result.out, f"== Kill candidates (never python-build) ==\n  1. opencode PID {script.pid} (7M, 01:00)\n     kill {script.pid}\n\n== Apply (SIGINT, high-confidence only) ==\n  opencode PID {script.pid}: SIGINT sent, exited\n  done")?
  xsh_test.has("watchman", result.out, "== watchman ==\n  not running\n")?
  xsh_test.running("editor", editor.child)?
  xsh_test.running("log reader", serving.child)
}

proc hold_dummy(world: World, marker: Str) -> Result[Dummy, Error] {
  let child = xsh_test.hold(marker)?
  Ok(Dummy(pid: child.pid, child: child))
}

proc apply_signals_only_confirmed_targets(world: World) -> Result[Unit, Error] {
  helpers(world, true)?
  let served = hold_dummy(world, "301.1")?
  defer { served.child.cancel("KILL") }
  let pane = hold_dummy(world, "301.2")?
  defer { pane.child.cancel("KILL") }
  let guarded = hold_dummy(world, "301.3")?
  defer { guarded.child.cancel("KILL") }
  let changed = hold_dummy(world, "301.4")?
  defer { changed.child.cancel("KILL") }
  let ghost = hold_dummy(world, "301.5")?
  ghost.child.cancel("KILL")?
  fp"{world.data}/serve.pid".write(f"{served.pid}\n")?
  fp"{world.data}/changed-{changed.pid}".write("sleep unrelated\n")?
  fp"{world.data}/ps.txt".write(f"  {served.pid}  500000 00:30 opencode serve --service\n  {pane.pid}  400000 00:31 opencode pane\n  {guarded.pid}  300000 00:32 opencode python-build keep\n  {changed.pid}  200000 00:33 opencode old\n  {ghost.pid}  100000 00:34 opencode ghost\n")?
  let result = report(world, ["--top", "1", "--apply"])?
  xsh_test.same_int(result.err, result.code, 0)?
  let applied = result.out.split("== Apply (SIGINT, high-confidence only) ==\n")
  xsh_test.same_int("apply sections", applied.len(), 2)?
  let want = f"  opencode PID {pane.pid}: SIGINT sent, exited\n  opencode PID {guarded.pid}: skipped, protected (opencode python-build keep)\n  opencode PID {changed.pid}: skipped, command changed (sleep unrelated)\n  opencode PID {ghost.pid}: already gone\n  opencode serve PID {served.pid} is this session's server; signaling last\n  opencode serve PID {served.pid}: SIGINT sent, exited\n  done (re-run without --apply to confirm)\n\nNote: after ~14d uptime only a reboot fully clears the compressor.\n"
  xsh_test.same("apply", applied[1], want)?
  xsh_test.running("protected", guarded.child)?
  xsh_test.running("changed", changed.child)
}

proc apply_stops_a_stale_watchman_and_reports_when_nothing_is_safe(world: World) -> Result[Unit, Error] {
  helpers(world, false)?
  fp"{world.data}/ps.txt".write("  1  1000 01:00 /usr/bin/idle\n")?
  let idle = report(world, ["--top", "1", "--apply"])?
  xsh_test.same_int(idle.err, idle.code, 0)?
  xsh_test.has("idle", idle.out, "== Apply (SIGINT, high-confidence only) ==\n  nothing safe to signal\n  done (re-run without --apply to confirm)\n")?
  let stale = hold_dummy(world, "301.6")?
  defer { stale.child.cancel("KILL") }
  fp"{world.data}/ps.txt".write(f"  {stale.pid}  1000 01:00 /opt/homebrew/bin/watchman --foreground\n")?
  let result = report(world, ["--top", "1", "--apply"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.has("stale", result.out, f"  stale watchman PID {stale.pid}: SIGINT sent, exited\n")?
  xsh_test.has("stale", result.out, f"  stale daemon still alive (PID {stale.pid}) but client binary is gone; kill {stale.pid}\n")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let temp = fs.tempdir()?
  defer { temp.close()? }
  let root = temp.host_path()?.resolve()?
  let bin = fp"{root}/opt/homebrew/bin"
  bin.mkdir(parents: true)?
  fp"{root}/usr/local/bin".mkdir(parents: true)?
  let data = fp"{root}/data"
  data.mkdir(parents: true)?
  let world = World(root: root, bin: bin, data: data)
  match name {
    "help-and-usage-errors" => help_and_usage_errors(world)
    "report-matches-the-recorded-python-output" => report_matches_the_recorded_python_output(world)
    "top-count-slices-both-tables" => top_count_slices_both_tables(world)
    "sizes-round-half-to-even-like-python" => sizes_round_half_to_even_like_python(world)
    "missing-helpers-are-reported" => missing_helpers_are_reported(world)
    "a-process-whose-size-changed-is-listed" => a_process_whose_size_changed_is_listed(world)
    "a-name-on-a-command-line-is-not-the-program" => a_name_on_a_command_line_is_not_the_program(world)
    "apply-signals-only-confirmed-targets" => apply_signals_only_confirmed_targets(world)
    "apply-stops-a-stale-watchman-and-reports-when-nothing-is-safe" => apply_stops_a_stale_watchman_and_reports_when_nothing_is_safe(world)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "help-and-usage-errors", "report-matches-the-recorded-python-output", "top-count-slices-both-tables",
  "sizes-round-half-to-even-like-python", "missing-helpers-are-reported", "a-process-whose-size-changed-is-listed",
  "a-name-on-a-command-line-is-not-the-program", "apply-signals-only-confirmed-targets",
  "apply-stops-a-stale-watchman-and-reports-when-nothing-is-safe",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
