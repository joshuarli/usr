use xsh_test

type Fixture = {root: Path, bin: Path, real_ps: Str}

let source = p".".resolve()?
let pk = Path(env.get_or("PK_SCRIPT", f"{source}/dotfiles/base/.local/bin/pk")?)
let fz_stub = r"""#!/bin/sh
set -eu
if [ "${1:-}" = --help ]; then
    printf ' -m, --multi   Mark multiple candidates\n'
    exit 0
fi
printf '%s\n' "$*" >> "$PK_TEST_CALLS"
case "$PK_TEST_SELECTION" in
    CANCEL) exit 1 ;;
    ERROR) printf 'fz: terminal too small\n' >&2; exit 2 ;;
    QUERY) printf '%s\n' "$PK_TEST_QUERY"; exit 0 ;;
    SPOOF) printf '%s  fake process\n' "$PK_TEST_PID"; exit 0 ;;
    MIXED)
        awk -v pid="$PK_TEST_PID" '$1 == pid { print; exit }'
        printf '999999  invented process\n'
        exit 0 ;;
esac
data=$(cat)
printf '%s\n' "$data" > "$PK_TEST_CANDIDATES"
if [ "$PK_TEST_SELECTION" = DUP ]; then
    line=$(printf '%s\n' "$data" | awk -v pid="$PK_TEST_PID" '$1 == pid { print; exit }')
    printf '%s\n%s\n' "$line" "$line"
    exit 0
fi
for pid in $PK_TEST_SELECTION; do
    printf '%s\n' "$data" | awk -v pid="$pid" '$1 == pid { print; found=1; exit } END { if (!found) exit 9 }'
done
"""
let ps_stub = r"""#!/bin/sh
set -eu
if [ -n "${PK_TEST_STALE_PID:-}" ]; then
    previous=
    for arg do
        if [ "$previous" = '-p' ] && [ "$arg" = "$PK_TEST_STALE_PID" ]; then
            "$PK_TEST_REAL_PS" "$@" | awk '{ $3 = "WRONG_START"; print }'
            exit 0
        fi
        previous=$arg
    done
fi
exec "$PK_TEST_REAL_PS" "$@"
"""
let lsof_stub = r"""#!/bin/sh
set -eu
for pid in ${PK_TEST_PORT_PIDS:-}; do
    printf '%s\n' "$pid"
done
"""
let ss_stub = r"""#!/bin/sh
set -eu
for pid in ${PK_TEST_PORT_PIDS:-}; do
    printf 'LISTEN 0 511 127.0.0.1:4174 0.0.0.0:* users:(("node",pid=%s,fd=20))\n' "$pid"
done
[ -z "${PK_TEST_HIDDEN:-}" ] || printf 'LISTEN 0 511 127.0.0.1:4174 0.0.0.0:*\n'
"""
let netstat_stub = r"""#!/bin/sh
printf 'tcp4       0      0  10.0.0.2.52001         10.0.0.9.4174          ESTABLISHED\n'
printf 'tcp4       0      0  127.0.0.1.41740        *.*                    LISTEN\n'
[ -z "${PK_TEST_HIDDEN:-}" ] || printf 'tcp4       0      0  127.0.0.1.4174         *.*                    LISTEN\n'
"""

proc fixture(root: Path) -> Result[Fixture, Error] {
  let bin = fp"{root}/bin"
  bin.mkdir()?
  xsh_test.write_exec(fp"{bin}/fz", fz_stub)?
  xsh_test.write_exec(fp"{bin}/ps", ps_stub)?
  xsh_test.write_exec(fp"{bin}/lsof", lsof_stub)?
  xsh_test.write_exec(fp"{bin}/ss", ss_stub)?
  xsh_test.write_exec(fp"{bin}/netstat", netstat_stub)?
  Ok(Fixture(root: root, bin: bin, real_ps: process.which("ps")?.display()))
}

proc run_pk(f: Fixture, argv: List[Str], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  var overlay: Map[Str] = {
    PATH: f"{f.bin}:{env.get_or("PATH", "")?}", PK_TEST_REAL_PS: f.real_ps, PK_TEST_CALLS: f"{f.root}/calls",
    PK_TEST_CANDIDATES: f"{f.root}/candidates", PK_TEST_SELECTION: "CANCEL", PK_TEST_QUERY: "sleep",
  }
  for {key, value} in extra {
    overlay[key] = value
  }
  xsh_test.exec([pk.display()] + argv, f.root, overlay: overlay, drop: [name for name in ["PK_TEST_STALE_PID", "PK_TEST_PORT_PIDS", "PK_TEST_HIDDEN"] if name not in extra], limit: 30s)
}

proc calls(f: Fixture) -> Result[List[Str], Error] {
  Ok(fp"{f.root}/calls".read_text()?.lines())
}

proc candidates(f: Fixture) -> Result[Str, Error] {
  fp"{f.root}/candidates".read_text()
}

proc sleeper(ignored: List[Str] = []) -> Result[ProcessHandle, Error] {
  xsh_test.hold("60", ignored)
}

proc terminated(label: Str, child: ProcessHandle, signal: Int = 15) -> Result[Unit, Error] {
  xsh_test.killed_by(label, xsh_test.reaped([child], 5s)?, signal)
}

proc rejects(label: Str, result: xsh_test.Run, message: Str) -> Result[Unit, Error] {
  xsh_test.same_int(label, result.code, 1)?
  xsh_test.has(label, result.err, message)
}

proc foreign_pid(f: Fixture) -> Result[Int, Error] {
  var pid = 999999
  for _ in range(1000) {
    let listed = xsh_test.exec(["ps", "-p", f"{pid}"], f.root)?
    return Ok(pid) when listed.code != 0
    pid -= 1
  }
  Err(xsh_test.TestError.Failed("no unused process id found"))
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let f = fixture(scratch.host_path()?)?
  match name {
    "single-selection-sends-term" => {
      let child = sleeper()?
      defer { child.cancel("KILL")? }
      let result = run_pk(f, ["sleep"], {PK_TEST_SELECTION: f"{child.pid}"})?
      xsh_test.same_int(result.err, result.code, 0)?
      xsh_test.has("stdout", result.out, f"sent TERM to {child.pid}")?
      xsh_test.same_int("calls", calls(f)?.len(), 1)?
      xsh_test.has("multi", calls(f)?[0], "--multi")?
      xsh_test.has("query", calls(f)?[0], "--query=sleep")?
      terminated("child", child)
    }
    "candidate-leads-with-process-title" => {
      if !fp"/bin/sleep".exists()? {
        print "SKIP /bin/sleep unavailable"
        return Ok()
      }
      let child = spawn process.command_argv("/bin/sleep", ["/bin/sleep", "60"], stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null")?
      defer { child.cancel("KILL")? }
      time.sleep(300ms)?
      let result = run_pk(f, ["sleep"], {PK_TEST_SELECTION: f"{child.pid}"})?
      xsh_test.same_int(result.err, result.code, 0)?
      xsh_test.has("offered", candidates(f)?, f"{child.pid}  sleep  /bin/sleep 60")?
      terminated("child", child)
    }
    "marked-multiple-processes-killed-in-one-picker" => {
      let first = sleeper()?
      defer { first.cancel("KILL")? }
      let second = sleeper()?
      defer { second.cancel("KILL")? }
      let result = run_pk(f, ["sleep"], {PK_TEST_SELECTION: f"{second.pid} {first.pid}"})?
      xsh_test.same_int(result.err, result.code, 0)?
      xsh_test.expect(result.out.lines() == [f"pk: sent TERM to {second.pid}", f"pk: sent TERM to {first.pid}"], f"stdout: {result.out}")?
      xsh_test.same_int("calls", calls(f)?.len(), 1)?
      terminated("first", first)?
      terminated("second", second)
    }
    "cancel-does-not-signal" => {
      let child = sleeper()?
      defer { child.cancel("KILL")? }
      let result = run_pk(f, ["sleep"], {PK_TEST_SELECTION: "CANCEL"})?
      xsh_test.same_int("exit", result.code, 0)?
      xsh_test.same("stdout", result.out, "")?
      xsh_test.running("cancelled", child)
    }
    "picker-error-is-not-treated-as-cancel" => {
      let child = sleeper()?
      defer { child.cancel("KILL")? }
      let result = run_pk(f, ["sleep"], {PK_TEST_SELECTION: "ERROR"})?
      xsh_test.same_int("exit", result.code, 2)?
      xsh_test.has("stderr", result.err, "fz: terminal too small")?
      xsh_test.running("errored", child)
    }
    "unmatched-query-echo-is-not-a-pid" => {
      let child = sleeper()?
      defer { child.cancel("KILL")? }
      rejects("query echo", run_pk(f, ["nonexistent"], {PK_TEST_SELECTION: "QUERY"})?, "rejected invalid")?
      xsh_test.running("echoed", child)
    }
    "spoofed-row-is-rejected" => {
      let child = sleeper()?
      defer { child.cancel("KILL")? }
      rejects("spoof", run_pk(f, ["sleep"], {PK_TEST_SELECTION: "SPOOF", PK_TEST_PID: f"{child.pid}"})?, "rejected invalid")?
      xsh_test.running("spoofed", child)
    }
    "mixed-valid-and-invalid-selection-is-all-rejected" => {
      let child = sleeper()?
      defer { child.cancel("KILL")? }
      rejects("mixed", run_pk(f, ["sleep"], {PK_TEST_SELECTION: "MIXED", PK_TEST_PID: f"{child.pid}"})?, "rejected invalid")?
      xsh_test.running("mixed", child)
    }
    "duplicate-pid-rejected-before-signaling" => {
      let child = sleeper()?
      defer { child.cancel("KILL")? }
      rejects("duplicate", run_pk(f, ["sleep"], {PK_TEST_SELECTION: "DUP", PK_TEST_PID: f"{child.pid}"})?, "rejected duplicate")?
      xsh_test.running("duplicate", child)
    }
    "multiword-query-reaches-fz-unchanged" => {
      let result = run_pk(f, ["node", "server"], {PK_TEST_SELECTION: "CANCEL"})?
      xsh_test.same_int("exit", result.code, 0)?
      xsh_test.has("query", calls(f)?[0], "--query=node server")
    }
    "stale-pid-is-never-signaled" => {
      let child = sleeper()?
      defer { child.cancel("KILL")? }
      rejects("stale", run_pk(f, ["sleep"], {PK_TEST_SELECTION: f"{child.pid}", PK_TEST_STALE_PID: f"{child.pid}"})?, "process exited or changed")?
      xsh_test.running("stale", child)
    }
    "port-mode-offers-only-the-listening-process" => {
      let holder = sleeper()?
      defer { holder.cancel("KILL")? }
      let other = sleeper()?
      defer { other.cancel("KILL")? }
      let result = run_pk(f, ["-p", "4174"], {PK_TEST_SELECTION: f"{holder.pid}", PK_TEST_PORT_PIDS: f"{holder.pid}"})?
      xsh_test.same_int(result.err, result.code, 0)?
      xsh_test.same("stdout", result.out, f"pk: sent TERM to {holder.pid}\n")?
      xsh_test.has("prompt", calls(f)?[0], "--query= --prompt=")?
      let offered = candidates(f)?
      xsh_test.has("holder", offered, f"{holder.pid}  ")?
      xsh_test.lacks("other", offered, f"{other.pid}  ")?
      terminated("holder", holder)?
      xsh_test.running("other", other)
    }
    "port-without-listener-fails-loudly" => {
      let result = run_pk(f, ["-p", "4174"], {PK_TEST_SELECTION: "CANCEL"})?
      xsh_test.same_int("exit", result.code, 1)?
      xsh_test.has("stderr", result.err, "nothing is listening on TCP port 4174")?
      xsh_test.expect(!fp"{f.root}/calls".exists()?, "the picker ran without a listener")
    }
    "port-held-by-another-user-is-reported" => {
      let result = run_pk(f, ["-p", "4174"], {PK_TEST_SELECTION: "CANCEL", PK_TEST_PORT_PIDS: f"{foreign_pid(f)?}"})?
      xsh_test.same_int("exit", result.code, 1)?
      xsh_test.has("stderr", result.err, "owned by another user")
    }
    # Without root, ss and lsof do not say which process of another user holds the port.
    "port-held-by-a-hidden-process-is-reported" => {
      for system in ["Linux", "Darwin"] {
        xsh_test.write_exec(fp"{f.bin}/uname", f"#!/bin/sh\necho {system}\n")?
        rejects(system, run_pk(f, ["-p", "4174"], {PK_TEST_HIDDEN: "1"})?, "TCP port 4174 is held by a process owned by another user")?
        rejects(system, run_pk(f, ["-p", "4174"])?, "nothing is listening on TCP port 4174")?
      }
      Ok()
    }
    "invalid-port-is-rejected" => {
      for port in ["0", "65536", "abc", "", "-1"] {
        xsh_test.same_int(f"port {port}", run_pk(f, ["-p", port], {PK_TEST_SELECTION: "CANCEL"})?.code, 2)?
      }
      Ok()
    }
    "port-flag-requires-a-value" => {
      let result = run_pk(f, ["-p"])?
      xsh_test.same_int("exit", result.code, 2)?
      xsh_test.has("stderr", result.err, "-p requires a port")
    }
    "force-sends-sigkill-without-automatic-escalation" => {
      let child = sleeper(["TERM"])?
      defer { child.cancel("KILL")? }
      let term = run_pk(f, ["sleep"], {PK_TEST_SELECTION: f"{child.pid}"})?
      xsh_test.same_int(term.err, term.code, 0)?
      xsh_test.has("term", term.out, f"sent TERM to {child.pid}")?
      xsh_test.running("ignored TERM", child)?
      let killed = run_pk(f, ["-9", "sleep"], {PK_TEST_SELECTION: f"{child.pid}"})?
      xsh_test.same_int(killed.err, killed.code, 0)?
      xsh_test.has("kill", killed.out, f"sent KILL to {child.pid}")?
      terminated("child", child, 9)
    }
    "bare-prints-help" => {
      let bare = run_pk(f, [])?
      let help = run_pk(f, ["-h"])?
      xsh_test.same_int("exit", bare.code, 0)?
      xsh_test.same("stdout", bare.out, help.out)?
      xsh_test.same("stderr", bare.err, "")
    }
    "help" => {
      for flag in ["-h", "--help"] {
        let result = run_pk(f, [flag])?
        xsh_test.same_int(flag, result.code, 0)?
        xsh_test.has(flag, result.out, "Space marks")?
        xsh_test.has(flag, result.out, "\nExamples:\n")?
        for example in ["  pk python", "  pk -p 8080", "  pk -9 python"] {
          xsh_test.has(flag, result.out, example)?
        }
        for option in ["-p", "-9"] {
          xsh_test.has(flag, result.out, option + ",")?
        }
      }
      Ok()
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "single-selection-sends-term", "candidate-leads-with-process-title", "marked-multiple-processes-killed-in-one-picker",
  "cancel-does-not-signal", "picker-error-is-not-treated-as-cancel", "unmatched-query-echo-is-not-a-pid",
  "spoofed-row-is-rejected", "mixed-valid-and-invalid-selection-is-all-rejected", "duplicate-pid-rejected-before-signaling",
  "multiword-query-reaches-fz-unchanged", "stale-pid-is-never-signaled", "port-mode-offers-only-the-listening-process",
  "port-without-listener-fails-loudly", "port-held-by-another-user-is-reported",
  "port-held-by-a-hidden-process-is-reported", "invalid-port-is-rejected",
  "port-flag-requires-a-value", "force-sends-sigkill-without-automatic-escalation", "bare-prints-help", "help",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
